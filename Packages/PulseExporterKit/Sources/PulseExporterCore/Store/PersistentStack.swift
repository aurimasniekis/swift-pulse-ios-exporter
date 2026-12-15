import CoreData
import Foundation
import os

/// Errors surfaced by persistence. Each maps to an honest, user-visible state; none is swallowed.
public enum StorageError: Error, Sendable, Equatable {
    /// The device is locked and has not been unlocked since boot (file protection), so the database is unreadable.
    case protectedDataUnavailable
    /// The volume is full; the write was rolled back.
    case diskFull
    /// Free space is below the safety margin; new events are refused to protect the device and existing records.
    case lowDiskSpace(availableBytes: Int64)
    /// The configured queue limit was reached; new events are refused (existing ones are never evicted).
    case queueFull(String)
    /// The database could not be opened or written for another reason.
    case unavailable(String)

    public var userMessage: String {
        switch self {
        case .protectedDataUnavailable:
            "Storage is locked until the device is unlocked for the first time after a restart."
        case .diskFull:
            "The device storage is full. New events cannot be saved."
        case .lowDiskSpace(let bytes):
            "Free space is low (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))). New events are not being saved."
        case .queueFull(let detail):
            "The local queue limit was reached (\(detail)). New events are not being saved until the queue drains."
        case .unavailable(let detail):
            "The local database is unavailable: \(detail)"
        }
    }
}

/// Owns the Core Data container: location, file protection, migrations and recovery.
public final class PersistentStack: Sendable {
    public enum Location: Sendable {
        /// SQLite at `/dev/null`: a real SQLite store (uniqueness constraints, batch requests) that never touches disk.
        case inMemory
        case file(URL)
    }

    /// What happened while opening, for diagnostics.
    public struct OpenReport: Sendable, Equatable {
        public var migratedFrom: String?
        /// When an unreadable database was moved aside and a fresh one created, where the old file now lives.
        public var quarantinedTo: URL?
    }

    public let container: NSPersistentContainer
    public let location: Location
    public let report: OpenReport

    private init(container: NSPersistentContainer, location: Location, report: OpenReport) {
        self.container = container
        self.location = location
        self.report = report
    }

    /// Default on-disk location: `Application Support/PulseExporter/telemetry.sqlite`, excluded from device backups.
    public static func defaultStoreURL() throws -> URL {
        var dir = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("PulseExporter", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir.appendingPathComponent("telemetry.sqlite")
    }

    /// Opens (creating, migrating or recovering) the store.
    ///
    /// - Parameter isProtectedDataAvailable: when this returns false, open failures are reported as
    ///   `.protectedDataUnavailable` and the file is never touched (it is merely locked, not corrupt).
    public static func open(
        location: Location, versions: [ModelVersion] = ModelVersions.all,
        isProtectedDataAvailable: @Sendable () -> Bool = { true }
    ) throws(StorageError) -> PersistentStack {
        let models = versions.map { $0.build() }
        guard let current = models.last else { throw .unavailable("No model versions") }

        var migratedFrom: String?
        if case .file(let url) = location, FileManager.default.fileExists(atPath: url.path) {
            migratedFrom = Self.sourceVersion(of: url, versions: versions, models: models)
        }

        do {
            let container = try load(location: location, models: models, current: current)
            return PersistentStack(container: container, location: location, report: OpenReport(migratedFrom: migratedFrom))
        } catch {
            if !isProtectedDataAvailable() { throw .protectedDataUnavailable }
            let classified = classify(error)
            guard classified == nil, case .file(let url) = location, isCorruption(error) else {
                throw classified ?? .unavailable(describe(error))
            }
            // Unreadable (corrupt or from an unknown future version): keep the old file for inspection, never
            // delete it silently, and start a fresh store so collection can continue. Surfaced in diagnostics/UI.
            let quarantine = url.deletingLastPathComponent()
                .appendingPathComponent("telemetry-unreadable-\(Int(Date().timeIntervalSince1970)).sqlite")
            Logger.store.error("Database unreadable; moving aside: \(String(describing: error), privacy: .public)")
            moveStoreFiles(from: url, to: quarantine)
            do {
                let container = try load(location: location, models: models, current: current)
                return PersistentStack(
                    container: container, location: location,
                    report: OpenReport(migratedFrom: nil, quarantinedTo: quarantine))
            } catch {
                throw classify(error) ?? .unavailable(describe(error))
            }
        }
    }

    /// Detaches the store files (used before deleting them, and by tests that reopen a store).
    public func close() {
        let coordinator = container.persistentStoreCoordinator
        coordinator.performAndWait {
            for store in coordinator.persistentStores { try? coordinator.remove(store) }
        }
    }

    public func newContext() -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergePolicy.error
        context.undoManager = nil
        return context
    }

    // MARK: - Internals

    private static func load(
        location: Location, models: [NSManagedObjectModel], current: NSManagedObjectModel
    ) throws -> NSPersistentContainer {
        let container = NSPersistentContainer(name: "PulseExporter", managedObjectModel: current)
        let description: NSPersistentStoreDescription
        switch location {
        case .inMemory:
            description = NSPersistentStoreDescription(url: URL(fileURLWithPath: "/dev/null"))
        case .file(let url):
            description = NSPersistentStoreDescription(url: url)
            #if os(iOS)
                // Readable in the background after the first unlock (needed for locked-device collection and upload);
                // encrypted at rest until then. See docs/PRIVACY.md for the trade-off.
                description.setOption(
                    FileProtectionType.completeUntilFirstUserAuthentication as NSObject,
                    forKey: NSPersistentStoreFileProtectionKey)
            #endif
        }
        description.type = NSSQLiteStoreType
        description.shouldAddStoreAsynchronously = false
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        if models.count > 1 {
            description.setOption(stagedMigrationManager(models), forKey: NSPersistentStoreStagedMigrationManagerOptionKey)
        }
        container.persistentStoreDescriptions = [description]

        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        return container
    }

    /// One lightweight (inferred) stage per consecutive pair of model versions.
    static func stagedMigrationManager(_ models: [NSManagedObjectModel]) -> NSStagedMigrationManager {
        // A model becomes immutable once a coordinator uses it; only then is its version checksum stable.
        for model in models { _ = NSPersistentStoreCoordinator(managedObjectModel: model) }
        var stages: [NSMigrationStage] = []
        for (from, to) in zip(models, models.dropFirst()) {
            let stage = NSCustomMigrationStage(
                migratingFrom: NSManagedObjectModelReference(model: from, versionChecksum: from.versionChecksum),
                to: NSManagedObjectModelReference(model: to, versionChecksum: to.versionChecksum))
            stage.label = "\((from.versionIdentifiers.first as? String) ?? "?") → \((to.versionIdentifiers.first as? String) ?? "?")"
            stages.append(stage)
        }
        return NSStagedMigrationManager(stages)
    }

    private static func sourceVersion(of url: URL, versions: [ModelVersion], models: [NSManagedObjectModel]) -> String? {
        guard
            let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(
                type: .sqlite, at: url)
        else { return nil }
        for (version, model) in zip(versions, models).dropLast()
        where model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            return version.name
        }
        return nil
    }

    private static func moveStoreFiles(from url: URL, to destination: URL) {
        let fm = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: url.path + suffix)
            let dst = URL(fileURLWithPath: destination.path + suffix)
            if fm.fileExists(atPath: src.path) {
                try? fm.moveItem(at: src, to: dst)
            }
        }
    }

    /// Store files moved aside after a failed open, so "delete all local data" can remove them too.
    public static func quarantinedFiles(near url: URL) -> [URL] {
        let dir = url.deletingLastPathComponent()
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.lastPathComponent.hasPrefix("telemetry-unreadable-") }
    }

    public static func destroyStoreFiles(at url: URL) {
        let fm = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            try? fm.removeItem(at: URL(fileURLWithPath: url.path + suffix))
        }
        for file in quarantinedFiles(near: url) { try? fm.removeItem(at: file) }
    }
}

// MARK: - Error classification

/// SQLite result codes we care about (sqlite3.h).
enum SQLiteCode {
    static let full = 13
    static let corrupt = 11
    static let notADatabase = 26
    static let auth = 23
    static let ioErr = 10
    static let cantOpen = 14
}

func sqliteCodes(in error: Error) -> [Int] {
    var codes: [Int] = []
    var stack: [NSError] = [error as NSError]
    var seen = 0
    while let e = stack.popLast(), seen < 16 {
        seen += 1
        if e.domain == NSSQLiteErrorDomain { codes.append(e.code) }
        if let code = e.userInfo[NSSQLiteErrorDomain] as? Int { codes.append(code) }
        if let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError { stack.append(underlying) }
        if let multiple = e.userInfo[NSDetailedErrorsKey] as? [NSError] { stack.append(contentsOf: multiple) }
    }
    return codes
}

/// Maps Core Data/SQLite errors to `StorageError` cases that need distinct handling; nil for "other".
func classify(_ error: Error) -> StorageError? {
    if let storage = error as? StorageError { return storage }
    let ns = error as NSError
    let codes = sqliteCodes(in: error)
    if codes.contains(SQLiteCode.full) { return .diskFull }
    if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return .diskFull }
    if (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map({ $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC) }) == true {
        return .diskFull
    }
    if codes.contains(SQLiteCode.auth) { return .protectedDataUnavailable }
    return nil
}

func isCorruption(_ error: Error) -> Bool {
    let codes = sqliteCodes(in: error)
    if codes.contains(SQLiteCode.corrupt) || codes.contains(SQLiteCode.notADatabase) { return true }
    let ns = error as NSError
    return ns.domain == NSCocoaErrorDomain
        && [
            NSPersistentStoreIncompatibleVersionHashError, NSMigrationMissingSourceModelError,
            NSPersistentStoreInvalidTypeError, NSFileReadCorruptFileError,
        ].contains(ns.code)
}

func describe(_ error: Error) -> String {
    let ns = error as NSError
    return "\(ns.domain) \(ns.code)"
}

extension Logger {
    static let store = Logger(subsystem: LogSubsystem.name, category: "store")
    static let delivery = Logger(subsystem: LogSubsystem.name, category: "delivery")
    static let recorder = Logger(subsystem: LogSubsystem.name, category: "recorder")
    static let geocoding = Logger(subsystem: LogSubsystem.name, category: "geocoding")
}

public enum LogSubsystem {
    public static let name = "io.github.aurimasniekis.pulse-exporter"
}

import CoreData
import Foundation

public enum ZoneState: Int16, Codable, Sendable, Equatable {
    case unknown = 0, inside = 1, outside = 2

    public var label: String {
        switch self {
        case .unknown: "unknown"
        case .inside: "inside"
        case .outside: "outside"
        }
    }
}

public struct Geozone: Codable, Sendable, Equatable, Identifiable, Hashable {
    public static let minRadiusM: Double = 100
    public static let maxRadiusM: Double = 10_000
    public static let nameMaxLength = 80

    public var id: UUID
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var radiusM: Double
    public var enabled: Bool
    public var notifyOnEntry: Bool
    public var notifyOnExit: Bool
    public var createdAt: Date
    public var lastState: ZoneState
    public var lastStateAt: Date?

    public init(
        id: UUID = UUID(), name: String, latitude: Double, longitude: Double, radiusM: Double, enabled: Bool = true,
        notifyOnEntry: Bool = true, notifyOnExit: Bool = true, createdAt: Date = Date(), lastState: ZoneState = .unknown,
        lastStateAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusM = radiusM
        self.enabled = enabled
        self.notifyOnEntry = notifyOnEntry
        self.notifyOnExit = notifyOnExit
        self.createdAt = createdAt
        self.lastState = lastState
        self.lastStateAt = lastStateAt
    }

    public var center: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
    /// Monitoring identifier registered with Core Location.
    public var monitorIdentifier: String { id.uuidString }

    public enum ValidationError: Error, Equatable, Sendable {
        case emptyName, nameTooLong, invalidCenter, radiusOutOfRange(min: Double, max: Double)

        public var message: String {
            switch self {
            case .emptyName: "Enter a name."
            case .nameTooLong: "Use at most \(Geozone.nameMaxLength) characters."
            case .invalidCenter: "The center coordinate is not valid."
            case .radiusOutOfRange(let min, let max): "Radius must be between \(Int(min)) m and \(Int(max)) m."
            }
        }
    }

    /// Radius bounds: below ~100 m Core Location cannot reliably resolve boundaries; above 10 km is rarely what
    /// people mean by a zone. `platformMaxRadiusM` lets the app apply `maximumRegionMonitoringDistance` too.
    public func validate(platformMaxRadiusM: Double? = nil) -> [ValidationError] {
        var errors: [ValidationError] = []
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { errors.append(.emptyName) }
        if trimmed.count > Self.nameMaxLength { errors.append(.nameTooLong) }
        if !center.isValid { errors.append(.invalidCenter) }
        let maxRadius = min(Self.maxRadiusM, platformMaxRadiusM.flatMap { $0 > 0 ? $0 : nil } ?? .infinity)
        if !(Self.minRadiusM...maxRadius).contains(radiusM) {
            errors.append(.radiusOutOfRange(min: Self.minRadiusM, max: maxRadius))
        }
        return errors
    }
}

// MARK: - Reconciliation

/// What the platform can do for zone monitoring right now.
public struct ZoneMonitoringCapability: Sendable, Equatable {
    public var supported: Bool
    /// Always authorization is required for zone events while the app is not running.
    public var authorizedAlways: Bool
    public var authorizedWhenInUse: Bool
    public var maxMonitored: Int
    public var platformMaxRadiusM: Double?

    public init(supported: Bool, authorizedAlways: Bool, authorizedWhenInUse: Bool, maxMonitored: Int = 20, platformMaxRadiusM: Double? = nil) {
        self.supported = supported
        self.authorizedAlways = authorizedAlways
        self.authorizedWhenInUse = authorizedWhenInUse
        self.maxMonitored = maxMonitored
        self.platformMaxRadiusM = platformMaxRadiusM
    }
}

public enum ZoneMonitoringStatus: Sendable, Equatable {
    case monitored
    /// Registered, but with When In Use permission events only arrive while the app is in use.
    case monitoredWhileInUse
    case disabled
    case overLimit(limit: Int)
    case permissionRequired
    case unsupported
    case invalid(String)

    public var label: String {
        switch self {
        case .monitored: "Monitored"
        case .monitoredWhileInUse: "Monitored only while the app is in use (needs Always for background)"
        case .disabled: "Disabled"
        case .overLimit(let limit): "Not monitored: limit of \(limit) zones reached"
        case .permissionRequired: "Not monitored: needs location permission"
        case .unsupported: "Not monitored: unsupported on this device"
        case .invalid(let reason): "Not monitored: \(reason)"
        }
    }

    public var isMonitored: Bool { self == .monitored || self == .monitoredWhileInUse }
}

/// A condition currently registered with the platform monitor.
public struct RegisteredZoneCondition: Sendable, Equatable {
    public var identifier: String
    public var latitude: Double
    public var longitude: Double
    public var radiusM: Double

    public init(identifier: String, latitude: Double, longitude: Double, radiusM: Double) {
        self.identifier = identifier
        self.latitude = latitude
        self.longitude = longitude
        self.radiusM = radiusM
    }
}

public struct ZoneReconciliationPlan: Sendable, Equatable {
    public var add: [Geozone] = []
    public var remove: [String] = []
    public var statuses: [UUID: ZoneMonitoringStatus] = [:]
}

/// Computes the minimal set of changes to bring platform registrations in line with persisted zones.
public enum ZoneReconciler {
    public static func plan(
        zones: [Geozone], registered: [RegisteredZoneCondition], capability: ZoneMonitoringCapability
    ) -> ZoneReconciliationPlan {
        var plan = ZoneReconciliationPlan()
        var wanted: [String: Geozone] = [:]
        var monitoredCount = 0
        let canMonitor = capability.supported && (capability.authorizedAlways || capability.authorizedWhenInUse)

        // Oldest first, so creating a new zone never silently displaces an existing one.
        for zone in zones.sorted(by: { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }) {
            if !zone.enabled {
                plan.statuses[zone.id] = .disabled
                continue
            }
            if let error = zone.validate(platformMaxRadiusM: capability.platformMaxRadiusM).first {
                plan.statuses[zone.id] = .invalid(error.message)
                continue
            }
            if !capability.supported {
                plan.statuses[zone.id] = .unsupported
                continue
            }
            if !canMonitor {
                plan.statuses[zone.id] = .permissionRequired
                continue
            }
            if monitoredCount >= capability.maxMonitored {
                plan.statuses[zone.id] = .overLimit(limit: capability.maxMonitored)
                continue
            }
            monitoredCount += 1
            plan.statuses[zone.id] = capability.authorizedAlways ? .monitored : .monitoredWhileInUse
            wanted[zone.monitorIdentifier] = zone
        }

        let registeredById = Dictionary(registered.map { ($0.identifier, $0) }, uniquingKeysWith: { a, _ in a })
        for condition in registered {
            guard let zone = wanted[condition.identifier] else {
                plan.remove.append(condition.identifier)
                continue
            }
            if !sameGeometry(zone, condition) {
                // Geometry changed: re-register (remove + add).
                plan.remove.append(condition.identifier)
            }
        }
        for (identifier, zone) in wanted {
            if let existing = registeredById[identifier], sameGeometry(zone, existing) { continue }
            plan.add.append(zone)
        }
        plan.add.sort { $0.createdAt < $1.createdAt }
        plan.remove.sort()
        return plan
    }

    static func sameGeometry(_ zone: Geozone, _ condition: RegisteredZoneCondition) -> Bool {
        abs(zone.latitude - condition.latitude) < 1e-7 && abs(zone.longitude - condition.longitude) < 1e-7
            && abs(zone.radiusM - condition.radiusM) < 0.01
    }
}

/// Turns monitor state reports into transitions. Never emits a transition from `unknown`: the first determination
/// after adding a zone (or after a reset) only establishes the baseline.
/// Where a zone determination came from.
public enum ZoneEvidence: Sendable, Equatable {
    /// iOS region monitoring (`CLMonitor`): low power, works while the app is suspended, but can lag.
    case monitor
    /// A location fix the app received: `distanceM` from the centre, with the fix's horizontal accuracy.
    case location(distanceM: Double, accuracyM: Double)

    var label: String {
        switch self {
        case .monitor: "monitor"
        case .location: "location"
        }
    }
}

/// Decides inside/outside from a single location fix, only when the fix is clear enough.
///
/// - Inside: the whole uncertainty circle is within the zone (`distance + accuracy <= radius`).
/// - Outside: the whole uncertainty circle is beyond the zone plus a margin (`distance - accuracy >= radius + margin`),
///   so a fix wandering around the boundary does not flap between states.
/// - Anything in between, or a fix less accurate than `maxAccuracyM`, says nothing (`unknown`).
public enum ZoneFixClassifier {
    public static let maxAccuracyM: Double = 100

    public static func margin(for radiusM: Double) -> Double { max(25, radiusM * 0.1) }

    public static func classify(_ zone: Geozone, fix: Coordinate, accuracyM: Double) -> (state: ZoneState, distanceM: Double) {
        let distance = Coordinate(latitude: zone.latitude, longitude: zone.longitude).distance(to: fix)
        guard fix.isValid, accuracyM >= 0, accuracyM <= maxAccuracyM else { return (.unknown, distance) }
        if distance + accuracyM <= zone.radiusM { return (.inside, distance) }
        if distance - accuracyM >= zone.radiusM + margin(for: zone.radiusM) { return (.outside, distance) }
        return (.unknown, distance)
    }

    /// Whether a monitor report should be applied, given what a recent clear fix says. iOS region monitoring can
    /// report late; when a fix from the last `freshness` seconds clearly contradicts it, the fix wins.
    public static let freshness: TimeInterval = 120

    public static func acceptsMonitorReport(_ reported: ZoneState, recentFix: ZoneState?) -> Bool {
        guard let recentFix, recentFix != .unknown, reported != .unknown else { return true }
        return recentFix == reported
    }
}

public enum ZoneTransitionDecider {
    public struct Result: Sendable, Equatable {
        public var newState: ZoneState
        /// Non-nil only for a real `inside` ↔ `outside` change that the zone is configured to report.
        public var transition: ZoneTransitionPayload?
    }

    public static func apply(_ reported: ZoneState, to zone: Geozone, evidence: ZoneEvidence = .monitor) -> Result {
        guard reported != .unknown, reported != zone.lastState else {
            // Unknown reports keep the last known state; same-state reports are not transitions.
            return Result(newState: reported == .unknown ? zone.lastState : reported, transition: nil)
        }
        guard zone.lastState != .unknown else { return Result(newState: reported, transition: nil) }
        let entering = reported == .inside
        guard entering ? zone.notifyOnEntry : zone.notifyOnExit else { return Result(newState: reported, transition: nil) }
        return Result(
            newState: reported,
            transition: ZoneTransitionPayload(
                zoneId: zone.id, zoneName: zone.name, transition: entering ? "enter" : "exit",
                centerLatitude: zone.latitude, centerLongitude: zone.longitude, radiusM: zone.radiusM,
                previousState: zone.lastState.label, detectedBy: evidence.label,
                distanceM: { if case .location(let d, _) = evidence { d.rounded() } else { nil } }(),
                fixAccuracyM: { if case .location(_, let a) = evidence { (a * 10).rounded() / 10 } else { nil } }()))
    }
}

// MARK: - Persistence

public actor GeozoneStore {
    private let context: NSManagedObjectContext

    public init(stack: PersistentStack) {
        self.context = stack.newContext()
    }

    public func all() throws(StorageError) -> [Geozone] {
        try run { ctx in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.zone)
            request.sortDescriptors = [NSSortDescriptor(key: "createdAtMicros", ascending: true)]
            return try ctx.fetch(request).map(Self.zone(from:))
        }
    }

    public func upsert(_ zone: Geozone) throws(StorageError) {
        try run { ctx in
            let row = try Self.row(zone.id, ctx) ?? NSManagedObject(entity: Self.entity(ctx), insertInto: ctx)
            row.setValue(zone.id, forKey: "id")
            row.setValue(zone.name, forKey: "name")
            row.setValue(zone.latitude, forKey: "latitude")
            row.setValue(zone.longitude, forKey: "longitude")
            row.setValue(zone.radiusM, forKey: "radiusM")
            row.setValue(zone.enabled, forKey: "enabled")
            row.setValue(zone.notifyOnEntry, forKey: "notifyOnEntry")
            row.setValue(zone.notifyOnExit, forKey: "notifyOnExit")
            row.setValue(WireTime.micros(zone.createdAt), forKey: "createdAtMicros")
            row.setValue(zone.lastState.rawValue, forKey: "lastState")
            row.setValue(zone.lastStateAt.map(WireTime.micros), forKey: "lastStateAtMicros")
            try ctx.save()
        }
    }

    public func updateState(id: UUID, state: ZoneState, at date: Date) throws(StorageError) {
        try run { ctx in
            guard let row = try Self.row(id, ctx) else { return }
            row.setValue(state.rawValue, forKey: "lastState")
            row.setValue(WireTime.micros(date), forKey: "lastStateAtMicros")
            try ctx.save()
        }
    }

    public func delete(id: UUID) throws(StorageError) {
        try run { ctx in
            if let row = try Self.row(id, ctx) { ctx.delete(row) }
            try ctx.save()
        }
    }

    public func deleteAll() throws(StorageError) {
        try run { ctx in
            for row in try ctx.fetch(NSFetchRequest<NSManagedObject>(entityName: E.zone)) { ctx.delete(row) }
            try ctx.save()
        }
    }

    private func run<T: Sendable>(_ body: @Sendable (NSManagedObjectContext) throws -> T) throws(StorageError) -> T {
        let ctx = context
        let result: Result<T, StorageError> = ctx.performAndWait {
            do { return .success(try body(ctx)) } catch {
                ctx.rollback()
                return .failure(classify(error) ?? .unavailable(describe(error)))
            }
        }
        return try result.get()
    }

    private static func entity(_ ctx: NSManagedObjectContext) -> NSEntityDescription {
        ctx.persistentStoreCoordinator?.managedObjectModel.entitiesByName[E.zone] ?? NSEntityDescription()
    }

    private static func row(_ id: UUID, _ ctx: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: E.zone)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try ctx.fetch(request).first
    }

    private static func zone(from row: NSManagedObject) -> Geozone {
        Geozone(
            id: row.value(forKey: "id") as? UUID ?? UUID(),
            name: row.value(forKey: "name") as? String ?? "",
            latitude: row.value(forKey: "latitude") as? Double ?? 0,
            longitude: row.value(forKey: "longitude") as? Double ?? 0,
            radiusM: row.value(forKey: "radiusM") as? Double ?? Geozone.minRadiusM,
            enabled: row.value(forKey: "enabled") as? Bool ?? false,
            notifyOnEntry: row.value(forKey: "notifyOnEntry") as? Bool ?? true,
            notifyOnExit: row.value(forKey: "notifyOnExit") as? Bool ?? true,
            createdAt: WireTime.date(micros: row.value(forKey: "createdAtMicros") as? Int64 ?? 0),
            lastState: ZoneState(rawValue: row.value(forKey: "lastState") as? Int16 ?? 0) ?? .unknown,
            lastStateAt: (row.value(forKey: "lastStateAtMicros") as? Int64).map(WireTime.date(micros:)))
    }
}

import CoreData
import Foundation
import Synchronization
import os

public enum QueueStatus: Int16, Sendable, Codable {
    case pending = 0
    /// Dead-lettered: the server permanently rejected it. Kept visible until the user retries or deletes it.
    case failed = 1
}

public struct StorageLimits: Codable, Sendable, Equatable {
    public var maxEvents: Int
    public var maxBytes: Int64
    /// New events are refused when the volume has less free space than this.
    public var minFreeDiskBytes: Int64

    public init(maxEvents: Int = 100_000, maxBytes: Int64 = 200 * 1024 * 1024, minFreeDiskBytes: Int64 = 50 * 1024 * 1024) {
        self.maxEvents = maxEvents
        self.maxBytes = maxBytes
        self.minFreeDiskBytes = minFreeDiskBytes
    }
}

public struct QueueStats: Sendable, Equatable {
    public var pendingCount: Int = 0
    /// Pending events bound to the current destination (sendable now).
    public var sendableCount: Int = 0
    /// Pending events bound to another destination or to none. They are never sent without an explicit choice.
    public var unboundCount: Int = 0
    public var failedCount: Int = 0
    public var totalBytes: Int64 = 0
    public var oldestPendingOccurredAt: Date?

    public init() {}
    public var totalCount: Int { pendingCount + failedCount }
}

public struct QueuedEventSummary: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var type: String
    public var occurredAt: Date
    public var recordedAt: Date
    public var sequence: Int64
    public var status: QueueStatus
    public var attempts: Int
    public var lastError: String?
    public var bytes: Int64
    public var destination: String?
}

public struct QueuedEventRecord: Sendable, Equatable {
    public var event: TelemetryEvent
    public var summary: QueuedEventSummary
}

public enum DeliveryLogOutcome: String, Codable, Sendable {
    case delivered, retrying, deadLettered = "dead_lettered", blocked, cancelled
}

public struct DeliveryLogEntry: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var at: Date
    public var eventId: UUID?
    public var eventType: String?
    public var outcome: DeliveryLogOutcome
    public var httpStatus: Int?
    /// Already sanitized.
    public var message: String?
    public var latencyMs: Int
    public var duplicate: Bool
    public var serverSequence: Int64?

    public init(
        id: UUID = UUID(), at: Date, eventId: UUID?, eventType: String?, outcome: DeliveryLogOutcome, httpStatus: Int?,
        message: String?, latencyMs: Int, duplicate: Bool = false, serverSequence: Int64? = nil
    ) {
        self.id = id
        self.at = at
        self.eventId = eventId
        self.eventType = eventType
        self.outcome = outcome
        self.httpStatus = httpStatus
        self.message = message
        self.latencyMs = latencyMs
        self.duplicate = duplicate
        self.serverSequence = serverSequence
    }
}

/// Lifetime counters, persisted with the data they describe (same transaction) so they survive crashes truthfully.
public enum CounterKey: String, Sendable, CaseIterable {
    case recorded, delivered, retried, deadLettered = "dead_lettered", duplicates
    case refused, geocodeLookups = "geocode_lookups", geocodeFailures = "geocode_failures"
    case geocodeCacheHits = "geocode_cache_hits"
}

public struct LifetimeCounters: Sendable, Equatable {
    public var values: [CounterKey: Int64] = [:]
    public init() {}
    public subscript(_ key: CounterKey) -> Int64 { values[key] ?? 0 }
}

/// Durable FIFO-by-occurrence queue on Core Data. One private-queue context, accessed only from this actor.
///
/// Ordering: pending events are delivered by `(occurredAt, sequence)`. `sequence` is allocated from a persisted
/// counter in the same save as the insert, so it is unique and strictly increasing across launches and crashes.
/// A sensor callback that arrives late is still delivered in occurrence order relative to what is *still queued*;
/// events already delivered are never reordered.
public actor EventStore {
    public static let deliveryLogCapacity = 500

    private let stack: PersistentStack
    private let context: NSManagedObjectContext
    private let time: any TimeSource
    private let freeDiskSpace: @Sendable () -> Int64?
    public var limits: StorageLimits

    private var totals: (count: Int, bytes: Int64)?
    private var freeSpaceCheck: (at: Date, bytes: Int64?)?
    private var logInsertsSinceTrim = 0

    /// Test hook: called before every save with the operation name; throwing simulates I/O failures.
    private let faultInjector = Mutex<(@Sendable (String) throws -> Void)?>(nil)

    public init(
        stack: PersistentStack, limits: StorageLimits = StorageLimits(), time: any TimeSource = SystemTimeSource(),
        freeDiskSpace: @escaping @Sendable () -> Int64? = { nil }
    ) {
        self.stack = stack
        self.context = stack.newContext()
        self.limits = limits
        self.time = time
        self.freeDiskSpace = freeDiskSpace
    }

    public func setLimits(_ limits: StorageLimits) { self.limits = limits }

    func setFaultInjector(_ injector: (@Sendable (String) throws -> Void)?) {
        faultInjector.withLock { $0 = injector }
    }

    // MARK: Enqueue

    /// Persists the event (assigning its durable sequence) before anything tries to deliver it.
    /// - Parameter destination: fingerprint of the endpoint the event may be sent to; nil when none is configured.
    @discardableResult
    public func enqueue(_ event: TelemetryEvent, destination: String?) throws(StorageError) -> TelemetryEvent {
        try checkCapacity()
        let result: Result<(TelemetryEvent, Int64), StorageError> = perform { ctx in
            let seq = try self.nextSequence(ctx)
            var stamped = event
            stamped.sequence = seq
            let body = try stamped.encodedForStorage()
            if body.count > PulseLimits.maxEventBytes {
                throw StorageError.unavailable("event exceeds \(PulseLimits.maxEventBytes) bytes")
            }
            let row = NSManagedObject(entity: self.entity(E.queuedEvent, ctx), insertInto: ctx)
            row.setValue(stamped.id, forKey: "id")
            row.setValue(seq, forKey: "sequence")
            row.setValue(WireTime.micros(stamped.occurredAt), forKey: "occurredAtMicros")
            row.setValue(WireTime.micros(stamped.recordedAt), forKey: "recordedAtMicros")
            row.setValue(stamped.type.rawValue, forKey: "type")
            row.setValue(body, forKey: "body")
            row.setValue(Int64(body.count), forKey: "bytes")
            row.setValue(QueueStatus.pending.rawValue, forKey: "status")
            row.setValue(destination, forKey: "destination")
            try self.bump(.recorded, by: 1, ctx)
            try self.save(ctx, "enqueue")
            return (stamped, Int64(body.count))
        }
        let (stamped, bytes) = try result.get()
        if var t = totals {
            t.count += 1
            t.bytes += bytes
            totals = t
        }
        return stamped
    }

    private func checkCapacity() throws(StorageError) {
        let t = try currentTotals()
        if t.count >= limits.maxEvents {
            throw .queueFull("\(limits.maxEvents) events")
        }
        if t.bytes >= limits.maxBytes {
            throw .queueFull(ByteCountFormatter.string(fromByteCount: limits.maxBytes, countStyle: .file))
        }
        let now = time.now()
        if freeSpaceCheck == nil || now.timeIntervalSince(freeSpaceCheck!.at) > 30 {
            freeSpaceCheck = (now, freeDiskSpace())
        }
        if let free = freeSpaceCheck?.bytes, free < limits.minFreeDiskBytes {
            throw .lowDiskSpace(availableBytes: free)
        }
    }

    /// Increments a lifetime counter outside of other operations (e.g. refused events, geocoding outcomes).
    public func increment(_ key: CounterKey, by amount: Int64 = 1) throws(StorageError) {
        try perform { ctx in
            try self.bump(key, by: amount, ctx)
            try self.save(ctx, "counter")
        }.get()
    }

    // MARK: Delivery side

    /// The next event to deliver to `destination`: the oldest pending by `(occurredAt, sequence)`.
    public func nextPending(destination: String) throws(StorageError) -> QueuedEventRecord? {
        try perform { ctx -> QueuedEventRecord? in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.queuedEvent)
            request.predicate = NSPredicate(
                format: "status == %d AND destination == %@", QueueStatus.pending.rawValue, destination)
            request.sortDescriptors = Self.queueOrder
            request.fetchLimit = 1
            guard let row = try ctx.fetch(request).first else { return nil }
            return try self.record(from: row)
        }.get()
    }

    public func markDelivered(id: UUID, log: DeliveryLogEntry) throws(StorageError) {
        let removedBytes = try perform { ctx -> Int64 in
            var removed: Int64 = 0
            if let row = try self.row(id, ctx) {
                removed = (row.value(forKey: "bytes") as? Int64) ?? 0
                ctx.delete(row)
            }
            try self.bump(.delivered, by: 1, ctx)
            if log.duplicate { try self.bump(.duplicates, by: 1, ctx) }
            self.insertLog(log, ctx)
            try self.save(ctx, "delivered")
            return removed
        }.get()
        adjustTotals(count: -1, bytes: -removedBytes)
        try trimLogIfNeeded()
    }

    /// A transient failure: the event stays pending (same id and payload) and will be retried.
    public func recordRetry(id: UUID, message: String, log: DeliveryLogEntry) throws(StorageError) {
        try perform { ctx in
            if let row = try self.row(id, ctx) {
                row.setValue(((row.value(forKey: "attempts") as? Int32) ?? 0) + 1, forKey: "attempts")
                row.setValue(message, forKey: "lastError")
                row.setValue(WireTime.micros(self.time.now()), forKey: "lastAttemptAtMicros")
            }
            try self.bump(.retried, by: 1, ctx)
            self.insertLog(log, ctx)
            try self.save(ctx, "retry")
        }.get()
        try trimLogIfNeeded()
    }

    /// Records a non-attempt outcome (blocked, cancelled) in the delivery log only.
    public func recordOutcome(_ log: DeliveryLogEntry, attemptedId: UUID? = nil, message: String? = nil) throws(StorageError) {
        try perform { ctx in
            if let attemptedId, let row = try self.row(attemptedId, ctx) {
                row.setValue(((row.value(forKey: "attempts") as? Int32) ?? 0) + 1, forKey: "attempts")
                row.setValue(message, forKey: "lastError")
                row.setValue(WireTime.micros(self.time.now()), forKey: "lastAttemptAtMicros")
            }
            self.insertLog(log, ctx)
            try self.save(ctx, "outcome")
        }.get()
        try trimLogIfNeeded()
    }

    /// Permanent rejection: move to the visible failed (dead-letter) state.
    public func markFailed(id: UUID, reason: String, log: DeliveryLogEntry) throws(StorageError) {
        try perform { ctx in
            if let row = try self.row(id, ctx) {
                row.setValue(QueueStatus.failed.rawValue, forKey: "status")
                row.setValue(((row.value(forKey: "attempts") as? Int32) ?? 0) + 1, forKey: "attempts")
                row.setValue(reason, forKey: "lastError")
                row.setValue(WireTime.micros(self.time.now()), forKey: "failedAtMicros")
            }
            try self.bump(.deadLettered, by: 1, ctx)
            self.insertLog(log, ctx)
            try self.save(ctx, "failed")
        }.get()
        try trimLogIfNeeded()
    }

    /// Moves failed events back to pending. They keep their ids, timestamps and sequence, so they are delivered in
    /// their original occurrence order relative to whatever is still queued.
    @discardableResult
    public func retryFailed(ids: [UUID]? = nil) throws(StorageError) -> Int {
        try perform { ctx -> Int in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.queuedEvent)
            request.predicate = Self.statusPredicate(.failed, ids: ids)
            let rows = try ctx.fetch(request)
            for row in rows {
                row.setValue(QueueStatus.pending.rawValue, forKey: "status")
                row.setValue(nil, forKey: "failedAtMicros")
            }
            try self.save(ctx, "retryFailed")
            return rows.count
        }.get()
    }

    @discardableResult
    public func deleteFailed(ids: [UUID]? = nil) throws(StorageError) -> Int {
        let n = try deleteRows(Self.statusPredicate(.failed, ids: ids))
        totals = nil
        return n
    }

    /// Binds every pending event not bound to `destination` (other endpoint or none) to it. Only called after the
    /// user explicitly chose to send previously collected events to the current endpoint.
    @discardableResult
    public func rebindUnbound(to destination: String) throws(StorageError) -> Int {
        try perform { ctx -> Int in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.queuedEvent)
            request.predicate = Self.unboundPredicate(destination)
            let rows = try ctx.fetch(request)
            for row in rows { row.setValue(destination, forKey: "destination") }
            try self.save(ctx, "rebind")
            return rows.count
        }.get()
    }

    @discardableResult
    public func deleteUnbound(currentDestination: String?) throws(StorageError) -> Int {
        let n = try deleteRows(Self.unboundPredicate(currentDestination))
        totals = nil
        return n
    }

    // MARK: Inspection

    public func stats(destination: String?) throws(StorageError) -> QueueStats {
        let t = try currentTotals()
        return try perform { ctx -> QueueStats in
            var s = QueueStats()
            s.totalBytes = t.bytes
            s.pendingCount = try self.count(Self.statusPredicate(.pending, ids: nil), ctx)
            s.failedCount = try self.count(Self.statusPredicate(.failed, ids: nil), ctx)
            s.unboundCount = try self.count(Self.unboundPredicate(destination), ctx)
            s.sendableCount = s.pendingCount - s.unboundCount
            let request = NSFetchRequest<NSDictionary>(entityName: E.queuedEvent)
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["occurredAtMicros"]
            request.predicate = Self.statusPredicate(.pending, ids: nil)
            request.sortDescriptors = Self.queueOrder
            request.fetchLimit = 1
            if let micros = try ctx.fetch(request).first?["occurredAtMicros"] as? Int64 {
                s.oldestPendingOccurredAt = WireTime.date(micros: micros)
            }
            return s
        }.get()
    }

    /// A bounded page of queued events for the UI (never loads the whole queue).
    public func page(status: QueueStatus, limit: Int = 50, offset: Int = 0) throws(StorageError) -> [QueuedEventSummary] {
        try perform { ctx -> [QueuedEventSummary] in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.queuedEvent)
            request.predicate = Self.statusPredicate(status, ids: nil)
            request.sortDescriptors = Self.queueOrder
            request.fetchLimit = min(max(limit, 1), 200)
            request.fetchOffset = max(offset, 0)
            request.propertiesToFetch = [
                "id", "type", "occurredAtMicros", "recordedAtMicros", "sequence", "status", "attempts", "lastError",
                "bytes", "destination",
            ]
            return try ctx.fetch(request).map(self.summary(from:))
        }.get()
    }

    public func record(id: UUID) throws(StorageError) -> QueuedEventRecord? {
        try perform { ctx -> QueuedEventRecord? in
            guard let row = try self.row(id, ctx) else { return nil }
            return try self.record(from: row)
        }.get()
    }

    public func recentLog(limit: Int = 100) throws(StorageError) -> [DeliveryLogEntry] {
        try perform { ctx -> [DeliveryLogEntry] in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.deliveryLog)
            request.sortDescriptors = [NSSortDescriptor(key: "atMicros", ascending: false)]
            request.fetchLimit = min(max(limit, 1), Self.deliveryLogCapacity)
            return try ctx.fetch(request).map { row in
                let status = (row.value(forKey: "httpStatus") as? Int32) ?? 0
                return DeliveryLogEntry(
                    id: row.value(forKey: "id") as? UUID ?? UUID(),
                    at: WireTime.date(micros: row.value(forKey: "atMicros") as? Int64 ?? 0),
                    eventId: row.value(forKey: "eventId") as? UUID,
                    eventType: row.value(forKey: "eventType") as? String,
                    outcome: DeliveryLogOutcome(rawValue: row.value(forKey: "outcome") as? String ?? "") ?? .cancelled,
                    httpStatus: status == 0 ? nil : Int(status),
                    message: row.value(forKey: "message") as? String,
                    latencyMs: Int(row.value(forKey: "latencyMs") as? Int64 ?? 0),
                    duplicate: row.value(forKey: "duplicate") as? Bool ?? false,
                    serverSequence: row.value(forKey: "serverSequence") as? Int64)
            }
        }.get()
    }

    public func counters() throws(StorageError) -> LifetimeCounters {
        try perform { ctx -> LifetimeCounters in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.meta)
            request.predicate = NSPredicate(format: "key BEGINSWITH %@", "counter.")
            var counters = LifetimeCounters()
            for row in try ctx.fetch(request) {
                guard let key = (row.value(forKey: "key") as? String)?.dropFirst("counter.".count),
                    let counter = CounterKey(rawValue: String(key))
                else { continue }
                counters.values[counter] = row.value(forKey: "intValue") as? Int64 ?? 0
            }
            return counters
        }.get()
    }

    /// Deletes the queue, the delivery log and the counters. The sequence counter is kept so sequences stay strictly
    /// increasing for this installation.
    public func deleteAll() throws(StorageError) {
        _ = try deleteRows(nil, entity: E.queuedEvent)
        _ = try deleteRows(nil, entity: E.deliveryLog)
        _ = try deleteRows(NSPredicate(format: "key BEGINSWITH %@", "counter."), entity: E.meta)
        totals = (0, 0)
    }

    // MARK: Internals

    static var queueOrder: [NSSortDescriptor] {
        [NSSortDescriptor(key: "occurredAtMicros", ascending: true), NSSortDescriptor(key: "sequence", ascending: true)]
    }

    static func statusPredicate(_ status: QueueStatus, ids: [UUID]?) -> NSPredicate {
        if let ids {
            return NSPredicate(format: "status == %d AND id IN %@", status.rawValue, ids)
        }
        return NSPredicate(format: "status == %d", status.rawValue)
    }

    static func unboundPredicate(_ destination: String?) -> NSPredicate {
        guard let destination else { return NSPredicate(format: "status == %d", QueueStatus.pending.rawValue) }
        return NSPredicate(
            format: "status == %d AND (destination == nil OR destination != %@)", QueueStatus.pending.rawValue,
            destination)
    }

    /// Runs `body` on the context's queue, rolling back and classifying any error.
    private func perform<T: Sendable>(
        _ body: @Sendable (NSManagedObjectContext) throws -> T
    ) -> Result<T, StorageError> {
        let ctx = context
        return ctx.performAndWait { () -> Result<T, StorageError> in
            do {
                return .success(try body(ctx))
            } catch {
                ctx.rollback()
                let mapped = classify(error) ?? .unavailable(describe(error))
                Logger.store.error("Store operation failed: \(String(describing: mapped), privacy: .public)")
                return .failure(mapped)
            }
        }
    }

    private nonisolated func save(_ ctx: NSManagedObjectContext, _ operation: String) throws {
        try faultInjector.withLock { $0 }?(operation)
        if ctx.hasChanges { try ctx.save() }
    }

    private nonisolated func entity(_ name: String, _ ctx: NSManagedObjectContext) -> NSEntityDescription {
        // Entities are defined by our own model; a missing one is a programming error caught by tests.
        ctx.persistentStoreCoordinator?.managedObjectModel.entitiesByName[name] ?? NSEntityDescription()
    }

    private nonisolated func row(_ id: UUID, _ ctx: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: E.queuedEvent)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try ctx.fetch(request).first
    }

    private nonisolated func count(_ predicate: NSPredicate, _ ctx: NSManagedObjectContext) throws -> Int {
        let request = NSFetchRequest<NSManagedObject>(entityName: E.queuedEvent)
        request.predicate = predicate
        return try ctx.count(for: request)
    }

    private nonisolated func nextSequence(_ ctx: NSManagedObjectContext) throws -> Int64 {
        let meta = try metaRow("sequence.next", ctx)
        let next = (meta.value(forKey: "intValue") as? Int64 ?? 0) + 1
        meta.setValue(next, forKey: "intValue")
        return next
    }

    private nonisolated func bump(_ key: CounterKey, by amount: Int64, _ ctx: NSManagedObjectContext) throws {
        let meta = try metaRow("counter.\(key.rawValue)", ctx)
        meta.setValue((meta.value(forKey: "intValue") as? Int64 ?? 0) + amount, forKey: "intValue")
    }

    private nonisolated func metaRow(_ key: String, _ ctx: NSManagedObjectContext) throws -> NSManagedObject {
        let request = NSFetchRequest<NSManagedObject>(entityName: E.meta)
        request.predicate = NSPredicate(format: "key == %@", key)
        request.fetchLimit = 1
        if let row = try ctx.fetch(request).first { return row }
        let row = NSManagedObject(entity: entity(E.meta, ctx), insertInto: ctx)
        row.setValue(key, forKey: "key")
        row.setValue(Int64(0), forKey: "intValue")
        return row
    }

    private nonisolated func insertLog(_ log: DeliveryLogEntry, _ ctx: NSManagedObjectContext) {
        let row = NSManagedObject(entity: entity(E.deliveryLog, ctx), insertInto: ctx)
        row.setValue(log.id, forKey: "id")
        row.setValue(WireTime.micros(log.at), forKey: "atMicros")
        row.setValue(log.eventId, forKey: "eventId")
        row.setValue(log.eventType, forKey: "eventType")
        row.setValue(log.outcome.rawValue, forKey: "outcome")
        row.setValue(Int32(log.httpStatus ?? 0), forKey: "httpStatus")
        row.setValue(log.message, forKey: "message")
        row.setValue(Int64(log.latencyMs), forKey: "latencyMs")
        row.setValue(log.duplicate, forKey: "duplicate")
        row.setValue(log.serverSequence, forKey: "serverSequence")
    }

    private func trimLogIfNeeded() throws(StorageError) {
        logInsertsSinceTrim += 1
        guard logInsertsSinceTrim >= 50 else { return }
        logInsertsSinceTrim = 0
        try perform { ctx in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.deliveryLog)
            request.sortDescriptors = [NSSortDescriptor(key: "atMicros", ascending: false)]
            request.fetchOffset = Self.deliveryLogCapacity
            for row in try ctx.fetch(request) { ctx.delete(row) }
            try self.save(ctx, "trimLog")
        }.get()
    }

    private func deleteRows(_ predicate: NSPredicate?, entity: String = E.queuedEvent) throws(StorageError) -> Int {
        // NSPredicate is immutable once built; it is only read on the context queue.
        nonisolated(unsafe) let predicate = predicate
        return try perform { ctx -> Int in
            let request = NSFetchRequest<NSManagedObject>(entityName: entity)
            request.predicate = predicate
            request.includesPropertyValues = false
            let rows = try ctx.fetch(request)
            for row in rows { ctx.delete(row) }
            try self.save(ctx, "delete")
            return rows.count
        }.get()
    }

    private func currentTotals() throws(StorageError) -> (count: Int, bytes: Int64) {
        if let totals { return totals }
        let computed = try perform { ctx -> (Int, Int64) in
            let countRequest = NSFetchRequest<NSManagedObject>(entityName: E.queuedEvent)
            let count = try ctx.count(for: countRequest)
            let sum = NSExpressionDescription()
            sum.name = "total"
            sum.expression = NSExpression(forFunction: "sum:", arguments: [NSExpression(forKeyPath: "bytes")])
            sum.expressionResultType = .integer64AttributeType
            let request = NSFetchRequest<NSDictionary>(entityName: E.queuedEvent)
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = [sum]
            let bytes = (try ctx.fetch(request).first?["total"] as? NSNumber)?.int64Value ?? 0
            return (count, bytes)
        }.get()
        totals = computed
        return computed
    }

    private func adjustTotals(count: Int, bytes: Int64) {
        guard var t = totals else { return }
        t.count = max(0, t.count + count)
        t.bytes = max(0, t.bytes + bytes)
        totals = t
    }

    private nonisolated func summary(from row: NSManagedObject) -> QueuedEventSummary {
        QueuedEventSummary(
            id: row.value(forKey: "id") as? UUID ?? UUID(),
            type: row.value(forKey: "type") as? String ?? "",
            occurredAt: WireTime.date(micros: row.value(forKey: "occurredAtMicros") as? Int64 ?? 0),
            recordedAt: WireTime.date(micros: row.value(forKey: "recordedAtMicros") as? Int64 ?? 0),
            sequence: row.value(forKey: "sequence") as? Int64 ?? 0,
            status: QueueStatus(rawValue: row.value(forKey: "status") as? Int16 ?? 0) ?? .pending,
            attempts: Int(row.value(forKey: "attempts") as? Int32 ?? 0),
            lastError: row.value(forKey: "lastError") as? String,
            bytes: row.value(forKey: "bytes") as? Int64 ?? 0,
            destination: row.value(forKey: "destination") as? String)
    }

    private nonisolated func record(from row: NSManagedObject) throws -> QueuedEventRecord {
        guard let body = row.value(forKey: "body") as? Data else {
            throw StorageError.unavailable("queued event without body")
        }
        return QueuedEventRecord(event: try TelemetryEvent.decodeStored(body), summary: summary(from: row))
    }
}

public enum PulseLimits {
    /// Pulse rejects payloads above ~1 MiB (`streams.MaxMsgSize - 8192`). Our events are tiny; this is a backstop.
    public static let maxEventBytes = (1 << 20) - 8192
}

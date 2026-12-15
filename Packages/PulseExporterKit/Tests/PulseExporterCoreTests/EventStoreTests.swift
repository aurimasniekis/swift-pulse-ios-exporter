import CoreData
import Foundation
import Testing

@testable import PulseExporterCore

@Suite("Durable event store")
struct EventStoreTests {
    let clock = TestClock()
    let dest = testDestination.fingerprint

    @Test func sequencesAreStrictlyIncreasing() async throws {
        let (store, _) = try makeStore(clock)
        var last: Int64 = 0
        for i in 0..<20 {
            let stored = try await store.enqueue(makeEvent(occurredAt: clock.now().addingTimeInterval(Double(i))), destination: dest)
            #expect(stored.sequence > last)
            last = stored.sequence
        }
    }

    @Test func deliversOldestOccurrenceFirstWithSequenceTieBreak() async throws {
        let (store, _) = try makeStore(clock)
        let t0 = clock.now()
        // Enqueued out of occurrence order (a delayed sensor callback), plus two events with identical timestamps.
        let late = try await store.enqueue(makeEvent(occurredAt: t0.addingTimeInterval(10)), destination: dest)
        let early = try await store.enqueue(makeEvent(occurredAt: t0), destination: dest)
        let tieA = try await store.enqueue(makeEvent(occurredAt: t0.addingTimeInterval(5)), destination: dest)
        let tieB = try await store.enqueue(makeEvent(occurredAt: t0.addingTimeInterval(5)), destination: dest)

        var order: [UUID] = []
        while let head = try await store.nextPending(destination: dest) {
            order.append(head.event.id)
            try await store.markDelivered(id: head.event.id, log: DeliveryLogEntry(at: clock.now(), eventId: head.event.id, eventType: nil, outcome: .delivered, httpStatus: 201, message: nil, latencyMs: 1))
        }
        #expect(order == [early.id, tieA.id, tieB.id, late.id])
        #expect(tieA.sequence < tieB.sequence)
    }

    @Test func eventsSurviveRelaunchWithIdsAndTimestampsIntact() async throws {
        let dir = temporaryDirectory()
        let url = dir.appendingPathComponent("telemetry.sqlite")
        let occurred = Date(timeIntervalSince1970: 1_797_356_701.004809)
        var ids: [UUID] = []
        var lastSequence: Int64 = 0
        do {
            let stack = try PersistentStack.open(location: .file(url))
            let store = EventStore(stack: stack, time: clock)
            for i in 0..<3 {
                let e = try await store.enqueue(makeEvent(occurredAt: occurred.addingTimeInterval(Double(i)), type: sampleLocation()), destination: dest)
                ids.append(e.id)
                lastSequence = e.sequence
            }
            stack.close()  // simulated termination
        }
        let reopened = try PersistentStack.open(location: .file(url))
        let store = EventStore(stack: reopened, time: clock)
        let head = try #require(try await store.nextPending(destination: dest))
        #expect(head.event.id == ids[0])
        #expect(WireTime.micros(head.event.occurredAt) == WireTime.micros(occurred))
        #expect(try await store.stats(destination: dest).pendingCount == 3)
        // Sequence keeps increasing across launches.
        let next = try await store.enqueue(makeEvent(occurredAt: occurred), destination: dest)
        #expect(next.sequence == lastSequence + 1)
    }

    @Test func refusesNewEventsAtQueueLimitWithoutEvicting() async throws {
        let (store, _) = try makeStore(clock, limits: StorageLimits(maxEvents: 3))
        for _ in 0..<3 { try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest) }
        await #expect(throws: StorageError.queueFull("3 events")) {
            try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        }
        #expect(try await store.stats(destination: dest).pendingCount == 3)
    }

    @Test func refusesWhenFreeDiskSpaceIsLow() async throws {
        let (store, _) = try makeStore(clock, freeDisk: 1024)
        await #expect(throws: StorageError.lowDiskSpace(availableBytes: 1024)) {
            try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        }
    }

    @Test func diskFullRollsBackAndKeepsExistingRecords() async throws {
        let (store, _) = try makeStore(clock)
        let kept = try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        await store.setFaultInjector { op in
            if op == "enqueue" {
                throw NSError(domain: NSSQLiteErrorDomain, code: 13, userInfo: [NSLocalizedDescriptionKey: "database or disk is full"])
            }
        }
        await #expect(throws: StorageError.diskFull) {
            try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        }
        await store.setFaultInjector(nil)
        let stats = try await store.stats(destination: dest)
        #expect(stats.pendingCount == 1)
        #expect(try await store.nextPending(destination: dest)?.event.id == kept.id)
        // The failed insert did not consume a sequence number permanently in a way that breaks ordering.
        let after = try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        #expect(after.sequence > kept.sequence)
    }

    @Test func protectedDataErrorIsClassified() {
        let locked = NSError(domain: NSCocoaErrorDomain, code: 256, userInfo: [NSSQLiteErrorDomain: 23])
        #expect(classify(locked) == .protectedDataUnavailable)
        let full = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        #expect(classify(full) == .diskFull)
    }

    @Test func failedOpenWhileLockedNeverTouchesTheFile() throws {
        let dir = temporaryDirectory()
        let url = dir.appendingPathComponent("telemetry.sqlite")
        try Data("not a database".utf8).write(to: url)
        #expect(throws: StorageError.protectedDataUnavailable) {
            _ = try PersistentStack.open(location: .file(url), isProtectedDataAvailable: { false })
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(PersistentStack.quarantinedFiles(near: url).isEmpty)
    }

    @Test func unreadableDatabaseIsMovedAsideVisibly() throws {
        let dir = temporaryDirectory()
        let url = dir.appendingPathComponent("telemetry.sqlite")
        try Data(repeating: 0x41, count: 8192).write(to: url)
        let stack = try PersistentStack.open(location: .file(url))
        #expect(stack.report.quarantinedTo != nil)
        #expect(PersistentStack.quarantinedFiles(near: url).count == 1)
        PersistentStack.destroyStoreFiles(at: url)
        #expect(PersistentStack.quarantinedFiles(near: url).isEmpty)
    }

    @Test func eventsBoundToAnotherDestinationAreNeverReturned() async throws {
        let (store, _) = try makeStore(clock)
        let other = PulseDestination(url: URL(string: "https://other.example.com/x")!, headerName: "Authorization").fingerprint
        let old = try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: other)
        let unbound = try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: nil)
        #expect(try await store.nextPending(destination: dest) == nil)
        var stats = try await store.stats(destination: dest)
        #expect(stats.unboundCount == 2)
        #expect(stats.sendableCount == 0)

        #expect(try await store.rebindUnbound(to: dest) == 2)
        #expect(try await store.nextPending(destination: dest)?.event.id == old.id)
        stats = try await store.stats(destination: dest)
        #expect(stats.unboundCount == 0)
        #expect(stats.sendableCount == 2)
        _ = unbound
    }

    @Test func deleteUnboundKeepsCurrentDestination() async throws {
        let (store, _) = try makeStore(clock)
        try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: "old")
        let current = try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        #expect(try await store.deleteUnbound(currentDestination: dest) == 1)
        #expect(try await store.nextPending(destination: dest)?.event.id == current.id)
    }

    @Test func failedEventsStayVisibleAndCanBeRetriedInOriginalOrder() async throws {
        let (store, _) = try makeStore(clock)
        let t0 = clock.now()
        let a = try await store.enqueue(makeEvent(occurredAt: t0), destination: dest)
        let b = try await store.enqueue(makeEvent(occurredAt: t0.addingTimeInterval(1)), destination: dest)
        let log = DeliveryLogEntry(at: t0, eventId: a.id, eventType: nil, outcome: .deadLettered, httpStatus: 422, message: "bad", latencyMs: 1)
        try await store.markFailed(id: a.id, reason: "bad", log: log)
        #expect(try await store.nextPending(destination: dest)?.event.id == b.id)
        let failed = try await store.page(status: .failed)
        #expect(failed.map(\.id) == [a.id])
        #expect(failed.first?.lastError == "bad")
        #expect(try await store.counters()[.deadLettered] == 1)

        #expect(try await store.retryFailed() == 1)
        #expect(try await store.nextPending(destination: dest)?.event.id == a.id)
    }

    @Test func retryKeepsEventAndCountsAttempts() async throws {
        let (store, _) = try makeStore(clock)
        let e = try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        for _ in 0..<3 {
            try await store.recordRetry(id: e.id, message: "HTTP 503", log: DeliveryLogEntry(at: clock.now(), eventId: e.id, eventType: nil, outcome: .retrying, httpStatus: 503, message: "HTTP 503", latencyMs: 2))
        }
        let head = try #require(try await store.nextPending(destination: dest))
        #expect(head.event == e)
        #expect(head.summary.attempts == 3)
        #expect(try await store.counters()[.retried] == 3)
    }

    @Test func deliveryLogIsBounded() async throws {
        let (store, _) = try makeStore(clock)
        for i in 0..<(EventStore.deliveryLogCapacity + 120) {
            try await store.recordOutcome(DeliveryLogEntry(at: clock.now().addingTimeInterval(Double(i)), eventId: nil, eventType: nil, outcome: .cancelled, httpStatus: nil, message: nil, latencyMs: 0))
        }
        let log = try await store.recentLog(limit: 10_000)
        #expect(log.count <= EventStore.deliveryLogCapacity + 50)
        #expect(log.first?.at == clock.now().addingTimeInterval(Double(EventStore.deliveryLogCapacity + 119)))
    }

    @Test func pagingNeverLoadsMoreThanRequested() async throws {
        let (store, _) = try makeStore(clock)
        for i in 0..<120 { try await store.enqueue(makeEvent(occurredAt: clock.now().addingTimeInterval(Double(i))), destination: dest) }
        #expect(try await store.page(status: .pending, limit: 50).count == 50)
        #expect(try await store.page(status: .pending, limit: 50, offset: 100).count == 20)
        #expect(try await store.page(status: .pending, limit: 5000).count == 120)  // capped at 200 per page
        let stats = try await store.stats(destination: dest)
        #expect(stats.totalBytes > 0)
        #expect(stats.oldestPendingOccurredAt == clock.now())
    }

    @Test func deleteAllKeepsSequenceMonotonic() async throws {
        let (store, _) = try makeStore(clock)
        let first = try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        try await store.deleteAll()
        #expect(try await store.stats(destination: dest).totalCount == 0)
        #expect(try await store.counters()[.recorded] == 0)
        let second = try await store.enqueue(makeEvent(occurredAt: clock.now()), destination: dest)
        #expect(second.sequence > first.sequence)
    }

    @Test func migratesFromPreviousModelVersion() async throws {
        let dir = temporaryDirectory()
        let url = dir.appendingPathComponent("telemetry.sqlite")
        let event = makeEvent(occurredAt: clock.now(), type: sampleLocation())
        do {
            let v1 = try PersistentStack.open(location: .file(url), versions: [.v1])
            try await EventStore(stack: v1, time: clock).enqueue(event, destination: dest)
            v1.close()
        }
        // A hypothetical v2 that adds an optional attribute, exercising the staged-migration path.
        let v2 = ModelVersion(name: "v2-test") {
            let model = ModelBuilder.v1()
            model.versionIdentifiers = ["v2-test"]
            let queued = model.entitiesByName[E.queuedEvent]!
            queued.properties.append(ModelBuilder.attr("note", .stringAttributeType, optional: true))
            return model
        }
        let migrated = try PersistentStack.open(location: .file(url), versions: [.v1, v2])
        #expect(migrated.report.migratedFrom == "v1")
        let head = try await EventStore(stack: migrated, time: clock).nextPending(destination: dest)
        #expect(head?.event == { var e = event; e.sequence = 1; return e }())
    }
}

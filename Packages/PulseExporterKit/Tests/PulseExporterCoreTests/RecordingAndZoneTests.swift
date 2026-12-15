import Foundation
import Testing

@testable import PulseExporterCore

@Suite("Geozones")
struct GeozoneTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let always = ZoneMonitoringCapability(supported: true, authorizedAlways: true, authorizedWhenInUse: true)

    func zone(_ name: String, created: TimeInterval = 0, radius: Double = 150, enabled: Bool = true, state: ZoneState = .unknown) -> Geozone {
        Geozone(name: name, latitude: 54.68, longitude: 25.28, radiusM: radius, enabled: enabled, createdAt: t0.addingTimeInterval(created), lastState: state)
    }

    func registered(_ z: Geozone, radius: Double? = nil) -> RegisteredZoneCondition {
        RegisteredZoneCondition(identifier: z.monitorIdentifier, latitude: z.latitude, longitude: z.longitude, radiusM: radius ?? z.radiusM)
    }

    @Test func reconcilesAddsRemovesAndGeometryChanges() {
        let keep = zone("keep")
        let add = zone("add", created: 1)
        let changed = zone("changed", created: 2)
        let disabled = zone("disabled", created: 3, enabled: false)
        let orphan = RegisteredZoneCondition(identifier: UUID().uuidString, latitude: 1, longitude: 1, radiusM: 200)
        let plan = ZoneReconciler.plan(
            zones: [keep, add, changed, disabled],
            registered: [registered(keep), registered(changed, radius: 999), registered(disabled), orphan],
            capability: always)
        #expect(Set(plan.add.map(\.id)) == [add.id, changed.id])
        #expect(Set(plan.remove) == [changed.monitorIdentifier, disabled.monitorIdentifier, orphan.identifier])
        #expect(plan.statuses[keep.id] == .monitored)
        #expect(plan.statuses[disabled.id] == .disabled)
    }

    @Test func respectsPlatformLimitOldestFirst() {
        let zones = (0..<25).map { zone("z\($0)", created: Double($0)) }
        let plan = ZoneReconciler.plan(zones: zones.shuffled(), registered: [], capability: always)
        #expect(plan.add.count == 20)
        #expect(plan.add.map(\.name) == (0..<20).map { "z\($0)" })
        #expect(plan.statuses[zones[24].id] == .overLimit(limit: 20))
    }

    @Test func permissionAndSupportAreReflected() {
        let z = zone("a")
        let denied = ZoneReconciler.plan(zones: [z], registered: [registered(z)], capability: ZoneMonitoringCapability(supported: true, authorizedAlways: false, authorizedWhenInUse: false))
        #expect(denied.statuses[z.id] == .permissionRequired)
        #expect(denied.remove == [z.monitorIdentifier], "stale registrations are removed")
        let whenInUse = ZoneReconciler.plan(zones: [z], registered: [], capability: ZoneMonitoringCapability(supported: true, authorizedAlways: false, authorizedWhenInUse: true))
        #expect(whenInUse.statuses[z.id] == .monitoredWhileInUse)
        let unsupported = ZoneReconciler.plan(zones: [z], registered: [], capability: ZoneMonitoringCapability(supported: false, authorizedAlways: true, authorizedWhenInUse: true))
        #expect(unsupported.statuses[z.id] == .unsupported)
        #expect(unsupported.add.isEmpty)
    }

    @Test func radiusConstraints() {
        #expect(!zone("tiny", radius: 50).validate().isEmpty)
        #expect(!zone("huge", radius: 50_000).validate().isEmpty)
        #expect(zone("ok", radius: 100).validate().isEmpty)
        #expect(!zone("platform", radius: 5000).validate(platformMaxRadiusM: 2000).isEmpty)
        let plan = ZoneReconciler.plan(zones: [zone("tiny", radius: 10)], registered: [], capability: always)
        if case .invalid = plan.statuses.values.first {} else { Issue.record("expected invalid") }
        #expect(!Geozone(name: " ", latitude: 0, longitude: 0, radiusM: 200).validate().isEmpty)
    }

    @Test func noSyntheticTransitionFromUnknown() {
        let z = zone("home", state: .unknown)
        let first = ZoneTransitionDecider.apply(.inside, to: z)
        #expect(first.newState == .inside)
        #expect(first.transition == nil, "initial determination is a baseline, not an entry")

        var known = z
        known.lastState = .inside
        let exit = ZoneTransitionDecider.apply(.outside, to: known)
        #expect(exit.transition?.transition == "exit")
        #expect(exit.transition?.previousState == "inside")
        #expect(ZoneTransitionDecider.apply(.inside, to: known).transition == nil, "same state")
        #expect(ZoneTransitionDecider.apply(.unknown, to: known).newState == .inside, "unknown keeps last known")
    }

    @Test func respectsEntryExitOptions() {
        var z = zone("work", state: .outside)
        z.notifyOnEntry = false
        let r = ZoneTransitionDecider.apply(.inside, to: z)
        #expect(r.newState == .inside)
        #expect(r.transition == nil)
    }

    @Test func zonesPersist() async throws {
        let stack = try PersistentStack.open(location: .inMemory)
        let store = GeozoneStore(stack: stack)
        var z = zone("Home")
        try await store.upsert(z)
        z.name = "Home sweet home"
        try await store.upsert(z)
        try await store.updateState(id: z.id, state: .inside, at: t0)
        let all = try await store.all()
        #expect(all.count == 1)
        #expect(all[0].name == "Home sweet home")
        #expect(all[0].lastState == .inside)
        try await store.delete(id: z.id)
        #expect(try await store.all().isEmpty)
    }
}

@Suite("Recording")
struct RecorderTests {
    let clock = TestClock()
    let identity = RecorderIdentity(installationId: "install-x", deviceLabel: "Lab iPad", producer: testProducer)

    func draft(_ offset: TimeInterval = 0) -> EventDraft {
        EventDraft(occurredAt: clock.now().addingTimeInterval(offset), payload: .devicePowerMode(PowerModePayload(lowPowerModeEnabled: true)))
    }

    @Test func stampsAndPersistsBeforeNotifying() async throws {
        let (store, _) = try makeStore(clock)
        let recorder = EventRecorder(store: store, identity: identity, destination: "d", time: clock)
        let seen = EmittedIDs()
        await recorder.addObserver { event in
            // Already durable when observers run.
            let persisted = try? await store.record(id: event.id)
            seen.append(event.id, persisted: persisted != nil)
        }
        let measured = clock.now().addingTimeInterval(-30)  // delayed callback
        let outcome = await recorder.record(EventDraft(occurredAt: measured, payload: sampleLocation()))
        guard case .stored(let event) = outcome else {
            Issue.record("expected stored, got \(outcome)")
            return
        }
        #expect(event.occurredAt == measured, "measurement time preserved")
        #expect(event.recordedAt == clock.now())
        #expect(event.installationId == "install-x")
        #expect(event.deviceLabel == "Lab iPad")
        #expect(event.sequence > 0)
        #expect(seen.all == [EmittedIDs.Item(id: event.id, persisted: true)])
    }

    @Test func buffersWhileStorageIsLockedAndFlushesInOrder() async throws {
        let recorder = EventRecorder(store: nil, identity: identity, destination: "d", time: clock, bufferCapacity: 3)
        var drafts: [EventDraft] = []
        for i in 0..<3 {
            let d = draft(Double(i))
            drafts.append(d)
            #expect(await recorder.record(d) == .buffered)
        }
        #expect(await recorder.record(draft(9)) == .refused(.protectedDataUnavailable), "bounded")
        var status = await recorder.status
        #expect(status.buffered == 3)
        #expect(status.lostWhileUnavailable == 1)

        let (store, _) = try makeStore(clock)
        await recorder.attach(store: store)
        status = await recorder.status
        #expect(status.buffered == 0)
        var order: [UUID] = []
        while let head = try await store.nextPending(destination: "d") {
            order.append(head.event.id)
            try await store.markDelivered(id: head.event.id, log: DeliveryLogEntry(at: clock.now(), eventId: nil, eventType: nil, outcome: .delivered, httpStatus: 201, message: nil, latencyMs: 0))
        }
        #expect(order == drafts.map(\.id))
    }

    @Test func refusalIsReportedHonestly() async throws {
        let (store, _) = try makeStore(clock, limits: StorageLimits(maxEvents: 1))
        let recorder = EventRecorder(store: store, identity: identity, destination: "d", time: clock)
        guard case .stored = await recorder.record(draft()) else {
            Issue.record("first should store")
            return
        }
        #expect(await recorder.record(draft(1)) == .refused(.queueFull("1 events")))
        let status = await recorder.status
        #expect(status.sessionRefused == 1)
        #expect(status.lastError == .queueFull("1 events"))
        #expect(try await store.counters()[.refused] == 1, "lifetime refusal counter persisted")
    }

    @Test func locationFilterRejectsInvalidAndDuplicateReadings() {
        var filter = LocationFilter()
        func evaluate(_ r: LocationReading) -> LocationFilterVerdict { filter.evaluate(r) }
        let t = clock.now()
        let base = Coordinate(latitude: 54.68, longitude: 25.28)
        #expect(evaluate(LocationReading(coordinate: base, horizontalAccuracyM: -1, timestamp: t)) == .reject("invalid_accuracy"))
        #expect(evaluate(LocationReading(coordinate: Coordinate(latitude: 0, longitude: 0), horizontalAccuracyM: 5, timestamp: t)) == .reject("invalid_coordinate"))
        #expect(evaluate(LocationReading(coordinate: base, horizontalAccuracyM: 5, timestamp: t)) == .accept)
        #expect(evaluate(LocationReading(coordinate: base, horizontalAccuracyM: 5, timestamp: t)) == .reject("not_newer_than_last"))
        #expect(evaluate(LocationReading(coordinate: base, horizontalAccuracyM: 5, timestamp: t.addingTimeInterval(-60))) == .reject("not_newer_than_last"))
        #expect(evaluate(LocationReading(coordinate: base, horizontalAccuracyM: 5, timestamp: t.addingTimeInterval(30))) == .reject("below_movement_threshold"))
        let movedCoord = Coordinate(latitude: 54.6805, longitude: 25.28)
        #expect(evaluate(LocationReading(coordinate: movedCoord, horizontalAccuracyM: 5, timestamp: t.addingTimeInterval(31))) == .accept)
        // Stationary samples still recorded after maxSilence.
        #expect(evaluate(LocationReading(coordinate: movedCoord, horizontalAccuracyM: 5, timestamp: t.addingTimeInterval(400))) == .accept)
        // System wakes bypass movement thresholds.
        #expect(evaluate(LocationReading(coordinate: movedCoord, horizontalAccuracyM: 50, timestamp: t.addingTimeInterval(401), trigger: "significant_change")) == .accept)
    }

    @Test func heartbeatIsOpportunisticAndNeverBackfilled() {
        var hb = HeartbeatPolicy(intervalS: 900)
        func due(_ d: Date) -> Bool { hb.takeIfDue(now: d) }
        let t = clock.now()
        #expect(due(t))
        #expect(!due(t.addingTimeInterval(600)))
        // App suspended for 3 hours: exactly one heartbeat when it runs again, not twelve.
        #expect(due(t.addingTimeInterval(3 * 3600)))
        #expect(!due(t.addingTimeInterval(3 * 3600 + 1)))
    }

    @Test func settingsDecodeOlderDocumentsWithDefaults() throws {
        let old = #"{"version":1,"collectionEnabled":true,"endpoint":{"url":"https://x.example.com/a","headerName":"Authorization","allowInsecureLocalHTTP":false}}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(s.collectionEnabled)
        #expect(s.endpoint.url == "https://x.example.com/a")
        #expect(s.preset == .balanced)
        #expect(s.geocoding.enabled == false, "minimal collection by default")
        #expect(s.motionEnabled == false)
        let store = InMemorySettingsStore()
        let id = store.installationId()
        #expect(store.resetInstallationId() != id)
    }

    @Test func userDefaultsSettingsRoundTrip() throws {
        let suite = "pulse-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)
        var s = store.load()
        #expect(s == AppSettings())
        s.deviceLabel = "Phone"
        s.preset = .adaptive
        store.save(s)
        #expect(UserDefaultsSettingsStore(defaults: defaults).load() == s)
        let id = store.installationId()
        #expect(UUID(uuidString: id) != nil)
        #expect(store.installationId() == id)
    }
}

final class EmittedIDs: Sendable {
    struct Item: Equatable, Sendable {
        var id: UUID
        var persisted: Bool
    }
    private let items = Mutex<[Item]>([])
    func append(_ id: UUID, persisted: Bool) { items.withLock { $0.append(Item(id: id, persisted: persisted)) } }
    var all: [Item] { items.withLock { $0 } }
}

import Synchronization

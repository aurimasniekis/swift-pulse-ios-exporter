import Foundation
import Synchronization
import Testing

@testable import PulseExporterCore

final class MockGeocoder: ReverseGeocoding {
    let providerID = "test.geocoder"
    private let state = Mutex<(calls: [Coordinate], inFlight: Int, maxInFlight: Int)>(([], 0, 0))
    private let responder: @Sendable (Coordinate, Int) throws(GeocodingError) -> [GeocodedPlace]
    private let nearby: (@Sendable (Coordinate, Double) throws(GeocodingError) -> [NearbyPlace])?
    private let nearbyCalls = Mutex<[(Coordinate, Double)]>([])
    private let latency: Duration

    init(
        latency: Duration = .zero,
        nearby: (@Sendable (Coordinate, Double) throws(GeocodingError) -> [NearbyPlace])? = nil,
        _ responder: @escaping @Sendable (Coordinate, Int) throws(GeocodingError) -> [GeocodedPlace]
    ) {
        self.responder = responder
        self.nearby = nearby
        self.latency = latency
    }

    var calls: [Coordinate] { state.withLock { $0.calls } }
    var nearbyLookups: Int { nearbyCalls.withLock { $0.count } }
    var supportsNearbyPlaces: Bool { nearby != nil }

    func nearbyPlaces(around coordinate: Coordinate, radiusM: Double) async throws(GeocodingError) -> [NearbyPlace] {
        nearbyCalls.withLock { $0.append((coordinate, radiusM)) }
        return try nearby?(coordinate, radiusM) ?? []
    }
    var maxInFlight: Int { state.withLock { $0.maxInFlight } }

    func reverseGeocode(_ coordinate: Coordinate, locale: String?) async throws(GeocodingError) -> [GeocodedPlace] {
        let index = state.withLock { s -> Int in
            s.calls.append(coordinate)
            s.inFlight += 1
            s.maxInFlight = max(s.maxInFlight, s.inFlight)
            return s.calls.count - 1
        }
        defer { state.withLock { $0.inFlight -= 1 } }
        if latency > .zero { try? await Task.sleep(for: latency) }
        return try responder(coordinate, index)
    }
}

actor MemoryGeocodeCache: GeocodeCaching {
    var entries: [String: GeocodeCacheEntry] = [:]
    func lookup(key: String) -> GeocodeCacheEntry? { entries[key] }
    func store(_ entry: GeocodeCacheEntry, maxEntries: Int) { entries[entry.key] = entry }
    func touch(key: String, at date: Date) {}
    func purge(olderThan date: Date) { entries = entries.filter { $0.value.fetchedAt >= date } }
    func removeAll() { entries = [:] }
    func count() -> Int { entries.count }
}

final class EmittedEvents: Sendable {
    private let drafts = Mutex<[EventDraft]>([])
    func append(_ d: EventDraft) { drafts.withLock { $0.append(d) } }
    var all: [EventDraft] { drafts.withLock { $0 } }
    var geocoded: [GeocodedPayload] {
        all.compactMap { if case .locationGeocoded(let p) = $0.payload { return p } else { return nil } }
    }
}

final class BacklogBox: Sendable {
    private let v: Mutex<Int>
    init(_ value: Int = 0) { v = Mutex(value) }
    var value: Int {
        get { v.withLock { $0 } }
        set { v.withLock { $0 = newValue } }
    }
}

@Suite("Reverse geocoding")
struct GeocodingTests {
    let clock = TestClock()
    let vilnius = Coordinate(latitude: 54.6872, longitude: 25.2797)
    let place = GeocodedPlace(name: "Cathedral Square", fullAddress: "Katedros a., Vilnius, Lithuania", shortAddress: "Katedros a.", locality: "Vilnius", regionCode: "LT", timeZone: "Europe/Vilnius")

    func coordinator(
        _ geocoder: MockGeocoder, cache: (any GeocodeCaching)? = nil, network: NetworkSwitch = NetworkSwitch(),
        backlog: BacklogBox = BacklogBox(), configure: (inout GeocodingSettings) -> Void = { _ in }
    ) -> (GeocodingCoordinator, EmittedEvents) {
        var settings = GeocodingSettings()
        settings.enabled = true
        settings.privacyAcknowledged = true
        configure(&settings)
        let emitted = EmittedEvents()
        let c = GeocodingCoordinator(
            geocoder: geocoder, cache: cache ?? MemoryGeocodeCache(), settings: settings, time: clock,
            sleeper: ClockSleeper(clock), networkAvailable: { network.available }, uploadBacklog: { backlog.value },
            emit: { emitted.append($0) })
        return (c, emitted)
    }

    func candidate(_ c: Coordinate, at offset: TimeInterval = 0, accuracy: Double = 15) -> GeocodeCandidate {
        GeocodeCandidate(eventId: UUID(), eventType: .locationSample, occurredAt: clock.now().addingTimeInterval(offset), coordinate: c, horizontalAccuracyM: accuracy)
    }

    func moved(_ metresNorth: Double) -> Coordinate {
        Coordinate(latitude: vilnius.latitude + metresNorth / 111_320, longitude: vilnius.longitude)
    }

    @Test func publishesCorrelatedEnrichmentWithCompletionTime() async throws {
        let geocoder = MockGeocoder(latency: .milliseconds(5)) { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder)
        let cand = candidate(vilnius, at: -42)
        clock.advance(0)
        #expect(await c.consider(cand))
        try await eventually { emitted.geocoded.count == 1 }
        let draft = try #require(emitted.all.first)
        let payload = try #require(emitted.geocoded.first)
        #expect(payload.originalEventId == cand.eventId)
        #expect(payload.originalOccurredAt == cand.occurredAt, "measurement time kept separately")
        #expect(draft.occurredAt == payload.completedAt, "enrichment occurs at completion")
        #expect(draft.occurredAt > cand.occurredAt)
        #expect(payload.sourceLatitude == vilnius.latitude)
        #expect(payload.cacheStatus == "miss")
        #expect(payload.provider == "test.geocoder")
        #expect(payload.place == place)
        #expect(draft.id != cand.eventId, "own stable id")
        let status = await c.status
        #expect(status.lookups == 1)
        #expect(status.lastSuccessAt != nil)
    }

    @Test func partialAndEmptyResultsAreKeptHonest() async throws {
        let partial = GeocodedPlace(locality: "Somewhere")
        let geocoder = MockGeocoder { _, i in i == 0 ? [partial] : [] }
        let (c, emitted) = coordinator(geocoder) { $0.minIntervalS = 0; $0.minDistanceM = 0 }
        await c.consider(candidate(vilnius))
        try await eventually { emitted.geocoded.count == 1 }
        #expect(emitted.geocoded[0].place == partial)
        #expect(emitted.geocoded[0].place?.fullAddress == nil, "missing components are not invented")
        clock.advance(1)
        await c.consider(candidate(moved(5000)))
        try await eventually { emitted.geocoded.count == 2 }
        #expect(emitted.geocoded[1].place == nil)
        #expect(emitted.geocoded[1].resultCount == 0)
        #expect(await c.status.noResults == 1)
    }

    @Test func appliesTimeAndMovementThresholds() async throws {
        let geocoder = MockGeocoder { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder) { $0.minIntervalS = 300; $0.minDistanceM = 250 }
        #expect(await c.consider(candidate(vilnius)))
        try await eventually { emitted.geocoded.count == 1 }
        clock.advance(600)
        #expect(await c.consider(candidate(moved(100))) == false, "moved too little")
        clock.advance(-590)
        #expect(await c.consider(candidate(moved(1000))) == false, "too soon")
        clock.advance(600)
        #expect(await c.consider(candidate(moved(1000))))
        #expect(await c.consider(candidate(vilnius, accuracy: 500)) == false, "inaccurate fixes are skipped")
    }

    @Test func coalescesToLatestCandidateWhileOffline() async throws {
        let network = NetworkSwitch(false)
        let geocoder = MockGeocoder { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder, network: network) { $0.minIntervalS = 0; $0.minDistanceM = 0 }
        var last: GeocodeCandidate?
        for i in 0..<50 {
            let cand = candidate(moved(Double(i) * 500), at: Double(i))
            await c.consider(cand)
            last = cand
        }
        try await eventually { await c.status.state == GeocodingStatus.State.waitingForNetwork }
        #expect(geocoder.calls.isEmpty)
        network.available = true
        await c.networkChanged(available: true)
        try await eventually { emitted.geocoded.count == 1 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(geocoder.calls.count == 1, "no backlog of historical lookups")
        #expect(emitted.geocoded.first?.originalEventId == last?.eventId)
    }

    @Test func uploadBacklogHasPriority() async throws {
        let backlog = BacklogBox(100)
        let geocoder = MockGeocoder { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder, backlog: backlog)
        await c.consider(candidate(vilnius))
        try await eventually { await c.status.state == .waitingForUploadBacklog }
        #expect(geocoder.calls.isEmpty)
        backlog.value = 0
        await c.backlogChanged()
        try await eventually { emitted.geocoded.count == 1 }
    }

    @Test func throttlingBacksOffAndRetriesOnlyTheLatestPoint() async throws {
        let geocoder = MockGeocoder { _, i throws(GeocodingError) in
            if i < 2 { throw .throttled }
            return [self.place]
        }
        let (c, emitted) = coordinator(geocoder)
        let cand = candidate(vilnius)
        await c.consider(cand)
        try await eventually { emitted.geocoded.count == 1 }
        #expect(geocoder.calls.count == 3)
        #expect(emitted.geocoded[0].originalEventId == cand.eventId)
        let status = await c.status
        #expect(status.failures == 2)
        #expect(status.lastError?.contains("rate limiting") == true)
    }

    @Test func failuresNeverBlockAndAreNotUploadErrors() async throws {
        let geocoder = MockGeocoder { _, _ throws(GeocodingError) in throw .failed("kCLErrorDomain error 2 token=abc") }
        let (c, emitted) = coordinator(geocoder)
        await c.consider(candidate(vilnius))
        try await eventually { await c.status.failures == 1 }
        #expect(emitted.all.isEmpty)
        let error = await c.status.lastError ?? ""
        #expect(!error.contains("abc"))
        #expect(await c.status.state == .idle)
    }

    @Test func cachedResultCarriesProvenanceAndDistance() async throws {
        let cache = MemoryGeocodeCache()
        let geocoder = MockGeocoder { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder, cache: cache)
        await c.consider(candidate(vilnius))
        try await eventually { emitted.geocoded.count == 1 }
        let fetchedAt = emitted.geocoded[0].completedAt
        clock.advance(120)

        let near = moved(10)
        let attached = try #require(await c.cachedAddress(for: near))
        #expect(attached.source == "cache")
        #expect(attached.fetchedAt == fetchedAt)
        #expect(abs(attached.distanceM - 10) < 0.5)
        #expect(attached.ageS == 120)
        #expect(attached.sourceLatitude == vilnius.latitude, "geocoded coordinate, not the new one")

        #expect(await c.cachedAddress(for: moved(40)) == nil, "beyond reuse radius")
    }

    @Test func cacheExpires() async throws {
        let cache = MemoryGeocodeCache()
        let geocoder = MockGeocoder { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder, cache: cache) { $0.cacheTTLHours = 1 }
        await c.consider(candidate(vilnius))
        try await eventually { emitted.geocoded.count == 1 }
        clock.advance(3599)
        #expect(await c.cachedAddress(for: vilnius) != nil)
        clock.advance(2)
        #expect(await c.cachedAddress(for: vilnius) == nil)
    }

    @Test func cacheHitIsPublishedAsHitNotFreshLookup() async throws {
        let cache = MemoryGeocodeCache()
        let geocoder = MockGeocoder { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder, cache: cache) { $0.minIntervalS = 0; $0.minDistanceM = 0 }
        await c.consider(candidate(vilnius))
        try await eventually { emitted.geocoded.count == 1 }
        clock.advance(60)
        await c.consider(candidate(moved(5)))
        try await eventually { emitted.geocoded.count == 2 }
        #expect(geocoder.calls.count == 1)
        let hit = emitted.geocoded[1]
        #expect(hit.cacheStatus == "hit")
        #expect(hit.cacheFetchedAt == emitted.geocoded[0].completedAt)
        #expect(hit.cacheDistanceM.map { abs($0 - 5) < 0.5 } == true)
    }

    @Test func staleInFlightResultIsDroppedAfterDisable() async throws {
        let geocoder = MockGeocoder(latency: .milliseconds(100)) { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder)
        await c.consider(candidate(vilnius))
        try await eventually { geocoder.calls.count == 1 }
        var off = await c.settings
        off.enabled = false
        await c.updateSettings(off)
        try await Task.sleep(for: .milliseconds(200))
        #expect(emitted.all.isEmpty)
        #expect(await c.latest == nil)
        #expect(await c.status.state == .disabled)
        #expect(await c.consider(candidate(vilnius)) == false)
    }

    @Test func singleLookupInFlight() async throws {
        let geocoder = MockGeocoder(latency: .milliseconds(20)) { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder) { $0.minIntervalS = 0; $0.minDistanceM = 0 }
        for i in 0..<5 {
            await c.consider(candidate(moved(Double(i) * 1000), at: Double(i)))
            try await Task.sleep(for: .milliseconds(5))
        }
        try await eventually {
            let status = await c.status
            return status.state == .idle && !status.hasPendingCandidate
        }
        #expect(geocoder.maxInFlight == 1)
        #expect(emitted.geocoded.count == geocoder.calls.count)
    }

    @Test func spatialKeysAreStableWithinACell() {
        let a = SpatialKey.key(for: vilnius, locale: "en")
        #expect(a == SpatialKey.key(for: vilnius, locale: "en"))
        #expect(a != SpatialKey.key(for: vilnius, locale: "lt"))
        #expect(a != SpatialKey.key(for: moved(200), locale: "en"))
    }

    @Test func freshnessFlagsOldOrDistantResults() {
        let resolved = ResolvedPlace(place: place, geocodedCoordinate: vilnius, fetchedAt: clock.now(), provider: "x", fromCache: false, forEventId: UUID())
        #expect(resolved.freshness(currentCoordinate: moved(10), now: clock.now()).isStale == false)
        #expect(resolved.freshness(currentCoordinate: moved(1000), now: clock.now()).isStale)
        #expect(resolved.freshness(currentCoordinate: vilnius, now: clock.now().addingTimeInterval(7200)).isStale)
    }

    @Test func coreDataCacheIsBoundedAndPurgeable() async throws {
        let stack = try PersistentStack.open(location: .inMemory)
        let cache = GeocodeCacheStore(stack: stack)
        for i in 0..<12 {
            let c = moved(Double(i) * 300)
            try await cache.store(GeocodeCacheEntry(key: SpatialKey.key(for: c, locale: nil), coordinate: c, locale: nil, provider: "p", place: place, resultCount: 1, fetchedAt: clock.now().addingTimeInterval(Double(i))), maxEntries: 10)
        }
        #expect(try await cache.count() == 10)
        let newest = moved(11 * 300)
        #expect(try await cache.lookup(key: SpatialKey.key(for: newest, locale: nil))?.place == place)
        try await cache.purge(olderThan: clock.now().addingTimeInterval(8))
        #expect(try await cache.count() == 4)
        try await cache.removeAll()
        #expect(try await cache.count() == 0)
    }
}

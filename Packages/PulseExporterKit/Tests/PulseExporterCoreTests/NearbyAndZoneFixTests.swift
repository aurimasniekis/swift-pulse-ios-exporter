import Foundation
import Testing

@testable import PulseExporterCore

@Suite("Nearby places")
struct NearbyPlacesTests {
    let clock = TestClock()
    let origin = Coordinate(latitude: 54.6872, longitude: 25.2797)
    let place = GeocodedPlace(name: "Katedros a. 1", shortAddress: "Katedros a. 1, Vilnius", locality: "Vilnius")

    /// `count` places spread north of the origin, 12 m apart, listed farthest first.
    func pois(_ count: Int) -> [NearbyPlace] {
        (1...count).reversed().map { i in
            NearbyPlace(
                name: "Place \(i)", category: i.isMultiple(of: 2) ? "cafe" : nil,
                latitude: origin.latitude + Double(i) * 12 / 111_320, longitude: origin.longitude, distanceM: -1)
        }
    }

    func coordinator(
        _ geocoder: MockGeocoder, cache: MemoryGeocodeCache = MemoryGeocodeCache(),
        zones: @escaping @Sendable (Coordinate, Double) async -> [String] = { _, _ in [] },
        configure: (inout GeocodingSettings) -> Void = { _ in }
    ) -> (GeocodingCoordinator, EmittedEvents) {
        var settings = GeocodingSettings()
        settings.enabled = true
        settings.privacyAcknowledged = true
        settings.minIntervalS = 0
        settings.minDistanceM = 0
        configure(&settings)
        let emitted = EmittedEvents()
        let c = GeocodingCoordinator(
            geocoder: geocoder, cache: cache, settings: settings, time: clock, sleeper: ClockSleeper(clock),
            networkAvailable: { true }, uploadBacklog: { 0 }, zonesContaining: zones, emit: { emitted.append($0) })
        return (c, emitted)
    }

    func candidate(_ c: Coordinate, accuracy: Double = 10) -> GeocodeCandidate {
        GeocodeCandidate(eventId: UUID(), eventType: .locationSample, occurredAt: clock.now(), coordinate: c, horizontalAccuracyM: accuracy)
    }

    @Test func closestTenAreSentWithDistancesFromTheFix() async throws {
        let all = pois(14)
        let geocoder = MockGeocoder(nearby: { _, _ in all }) { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder)
        await c.consider(candidate(origin))
        try await eventually { emitted.geocoded.count == 1 }
        let nearby = try #require(emitted.geocoded[0].place?.nearbyPlaces)
        #expect(nearby.count == 10)
        #expect(nearby.map(\.name) == (1...10).map { "Place \($0)" })
        #expect(nearby.first?.distanceM == 12)
        #expect(nearby.map(\.distanceM) == nearby.map(\.distanceM).sorted())
        #expect(emitted.geocoded[0].place?.shortAddress == place.shortAddress, "the address is unchanged")
    }

    @Test func fuzzyFixesSkipTheLookup() async throws {
        let geocoder = MockGeocoder(nearby: { _, _ in self.pois(3) }) { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder)
        await c.consider(candidate(origin, accuracy: 80))
        try await eventually { emitted.geocoded.count == 1 }
        #expect(geocoder.nearbyLookups == 0)
        #expect(emitted.geocoded[0].place?.nearbyPlaces == nil, "not looked up is not the same as none nearby")
    }

    @Test func providersWithoutSearchSendNoNearbyField() async throws {
        let geocoder = MockGeocoder { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder)
        await c.consider(candidate(origin))
        try await eventually { emitted.geocoded.count == 1 }
        #expect(emitted.geocoded[0].place?.nearbyPlaces == nil)
    }

    @Test func aFailedPlacesLookupKeepsTheAddress() async throws {
        let geocoder = MockGeocoder(nearby: { _, _ throws(GeocodingError) in throw .throttled }) { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder)
        await c.consider(candidate(origin))
        try await eventually { emitted.geocoded.count == 1 }
        #expect(emitted.geocoded[0].place?.shortAddress == place.shortAddress)
        #expect(emitted.geocoded[0].place?.nearbyPlaces == nil)
        #expect(await c.status.lastError?.contains("Nearby places") == true)
    }

    @Test func cacheHitsReuseNearbyPlacesAndOlderEntriesAreRefreshed() async throws {
        let cache = MemoryGeocodeCache()
        // An entry cached by a build without nearby places.
        await cache.store(
            GeocodeCacheEntry(
                key: SpatialKey.key(for: origin, locale: nil), coordinate: origin, locale: nil, provider: "test.geocoder",
                place: place, resultCount: 1, fetchedAt: clock.now()),
            maxEntries: 10)
        let geocoder = MockGeocoder(nearby: { _, _ in self.pois(2) }) { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder, cache: cache)
        await c.consider(candidate(origin))
        try await eventually { emitted.geocoded.count == 1 }
        #expect(emitted.geocoded[0].cacheStatus == "miss", "refreshed to add nearby places")
        #expect(emitted.geocoded[0].place?.nearbyPlaces?.count == 2)
        clock.advance(10)
        await c.consider(candidate(origin))
        try await eventually { emitted.geocoded.count == 2 }
        #expect(emitted.geocoded[1].cacheStatus == "hit")
        #expect(emitted.geocoded[1].place?.nearbyPlaces?.count == 2)
        #expect(geocoder.calls.count == 1)
        // A cached address attached to a location sample never carries the list.
        let attached = try #require(await c.cachedAddress(for: origin))
        #expect(attached.place.nearbyPlaces == nil)
    }

    @Test func placesWithoutAnAddressAreSentButNeverAttachedAsAnAddress() async throws {
        let geocoder = MockGeocoder(nearby: { _, _ in self.pois(1) }) { _, _ in [] }
        let (c, emitted) = coordinator(geocoder)
        await c.consider(candidate(origin))
        try await eventually { emitted.geocoded.count == 1 }
        #expect(emitted.geocoded[0].resultCount == 0)
        #expect(emitted.geocoded[0].place?.shortAddress == nil)
        #expect(emitted.geocoded[0].place?.nearbyPlaces?.map(\.name) == ["Place 1"])
        #expect(await c.cachedAddress(for: origin) == nil)
    }

    @Test func zonesContainingTheFixAreNamed() async throws {
        let geocoder = MockGeocoder { _, _ in [self.place] }
        let (c, emitted) = coordinator(geocoder, zones: { _, _ in ["Home"] })
        await c.consider(candidate(origin))
        try await eventually { emitted.geocoded.count == 1 }
        #expect(emitted.geocoded[0].zones == ["Home"])
    }

    @Test func nearbyPlacesEncodeInSnakeCase() throws {
        var p = place
        p.nearbyPlaces = [NearbyPlace(name: "Caffeine", category: "cafe", latitude: 54.1, longitude: 25.2, distanceM: 18)]
        let payload = GeocodedPayload(
            originalEventId: UUID(), originalEventType: "location.sample", originalOccurredAt: clock.now(),
            sourceLatitude: 54.1, sourceLongitude: 25.2, sourceHorizontalAccuracyM: 5, completedAt: clock.now(),
            provider: "apple.mapkit.reverse_geocoding", locale: nil, cacheStatus: "miss", place: p, resultCount: 1,
            zones: ["Home"])
        let event = makeEvent(occurredAt: clock.now(), type: .locationGeocoded(payload))
        let body = String(decoding: try PulseEventAdapter.prepare(event, destination: testDestination).body, as: UTF8.self)
        #expect(body.contains(#""nearby_places":[{"category":"cafe","distance_m":18,"latitude":54.1,"longitude":25.2,"name":"Caffeine"}]"#))
        #expect(body.contains(#""zones":["Home"]"#))
    }

    @Test func settingsSavedByOlderBuildsKeepTheirValues() throws {
        let old = #"{"enabled":true,"privacyAcknowledged":true,"minIntervalS":120,"minDistanceM":250,"maxHorizontalAccuracyM":100,"cacheTTLHours":24,"cacheReuseRadiusM":25,"backlogThreshold":25}"#
        let decoded = try JSONDecoder().decode(GeocodingSettings.self, from: Data(old.utf8))
        #expect(decoded.enabled)
        #expect(decoded.minIntervalS == 120)
        #expect(decoded.nearbyPlacesEnabled)
        #expect(decoded.nearbyLimit == 10)
    }
}

@Suite("Zones from location fixes")
struct ZoneFixTests {
    let zone = Geozone(name: "Home", latitude: 54.6872, longitude: 25.2797, radiusM: 100, lastState: .inside)

    func north(_ metres: Double) -> Coordinate {
        Coordinate(latitude: zone.latitude + metres / 111_320, longitude: zone.longitude)
    }

    @Test func clearFixesDecideAndBoundaryFixesDoNot() {
        #expect(ZoneFixClassifier.classify(zone, fix: north(40), accuracyM: 10).state == .inside)
        #expect(ZoneFixClassifier.classify(zone, fix: north(95), accuracyM: 10).state == .unknown, "uncertainty crosses the edge")
        #expect(ZoneFixClassifier.classify(zone, fix: north(130), accuracyM: 10).state == .unknown, "inside the margin")
        #expect(ZoneFixClassifier.classify(zone, fix: north(140), accuracyM: 10).state == .outside)
        #expect(ZoneFixClassifier.classify(zone, fix: north(3000), accuracyM: 150).state == .unknown, "too fuzzy")
        #expect(ZoneFixClassifier.classify(zone, fix: north(3000), accuracyM: -1).state == .unknown, "invalid accuracy")
    }

    @Test func drivingAwayIsAnExitFromTheFirstClearFix() throws {
        // Driving away: a fuzzy fix ~3 km out (ignored), then a clear one ~4.5 km out.
        let fuzzy = ZoneFixClassifier.classify(zone, fix: north(3000), accuracyM: 204)
        #expect(fuzzy.state == .unknown)
        let clear = ZoneFixClassifier.classify(zone, fix: north(4500), accuracyM: 10.8)
        #expect(clear.state == .outside)
        let result = ZoneTransitionDecider.apply(clear.state, to: zone, evidence: .location(distanceM: clear.distanceM, accuracyM: 10.8))
        let transition = try #require(result.transition)
        #expect(transition.transition == "exit")
        #expect(transition.detectedBy == "location")
        #expect(transition.distanceM == clear.distanceM.rounded())
        #expect(transition.fixAccuracyM == 10.8)
        // The monitor's late report of the same exit changes nothing.
        var updated = zone
        updated.lastState = result.newState
        #expect(ZoneTransitionDecider.apply(.outside, to: updated).transition == nil)
    }

    @Test func aMonitorReportContradictingAFreshFixIsIgnored() {
        #expect(ZoneFixClassifier.acceptsMonitorReport(.inside, recentFix: .outside) == false)
        #expect(ZoneFixClassifier.acceptsMonitorReport(.outside, recentFix: .outside))
        #expect(ZoneFixClassifier.acceptsMonitorReport(.inside, recentFix: nil))
        #expect(ZoneFixClassifier.acceptsMonitorReport(.inside, recentFix: .unknown))
    }

    @Test func monitorTransitionsSayWhereTheyCameFrom() throws {
        let outside = Geozone(name: "Office", latitude: 54.68, longitude: 25.28, radiusM: 150, lastState: .outside)
        let t = try #require(ZoneTransitionDecider.apply(.inside, to: outside).transition)
        #expect(t.detectedBy == "monitor")
        #expect(t.distanceM == nil)
    }
}

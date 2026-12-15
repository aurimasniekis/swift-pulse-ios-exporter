import Foundation
import Testing

@testable import PulseExporterCore

@Suite("Timestamps and encoding")
struct EncodingTests {
    @Test func wireTimeIsUTCWithMicroseconds() {
        let date = Date(timeIntervalSince1970: 1_797_356_701.004809)
        #expect(WireTime.format(date) == "2026-12-15T17:45:01.004809Z")
        #expect(WireTime.format(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00.000000Z")
        #expect(WireTime.format(micros: -1) == "1969-12-31T23:59:59.999999Z")
    }

    @Test func wireTimeRoundTripsAtMicrosecondPrecision() {
        for micros: Int64 in [0, 1, 999_999, 1_797_356_701_004_809, 4_102_444_800_000_001] {
            let s = WireTime.format(micros: micros)
            #expect(WireTime.parseMicros(s) == micros, "\(s)")
        }
    }

    @Test func parsesPulseStyleTimestamps() {
        // go-pulse formats ce-time with RFC3339Nano (nanoseconds, trailing zeros trimmed).
        #expect(WireTime.parseMicros("2026-10-23T10:11:12.5Z") == WireTime.parseMicros("2026-10-23T10:11:12.500000Z"))
        #expect(WireTime.parseMicros("2026-10-23T10:11:12.123456789Z") == WireTime.parseMicros("2026-10-23T10:11:12.123456Z"))
        #expect(WireTime.parseMicros("2026-10-23T12:11:12+02:00") == WireTime.parseMicros("2026-10-23T10:11:12Z"))
        #expect(WireTime.parse("not a date") == nil)
        #expect(WireTime.parse("2026-10-23T10:11:12.Z") == nil)
    }

    @Test func wireBodyMatchesDocumentedSchema() throws {
        let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00CF4FC964FF")!
        let occurred = Date(timeIntervalSince1970: 1_797_356_701.004809)
        var event = makeEvent(id: id, occurredAt: occurred, type: sampleLocation(), recordedAt: occurred.addingTimeInterval(2.5))
        event.sequence = 42
        event.context = CaptureContext(locationAuthorization: "always", locationAccuracy: "full", appState: "background")
        let request = try PulseEventAdapter.prepare(event, destination: testDestination)

        #expect(request.headers["Idempotency-Key"] == "6f9619ff-8b86-d011-b42d-00cf4fc964ff")
        #expect(request.headers["Ce-Type"] == "iosexporter.location.sample.v1")
        #expect(request.headers["Ce-Source"] == "pulse-ios-exporter")
        #expect(request.headers["Content-Type"] == "application/json")
        #expect(request.headers.keys.contains { $0.lowercased() == "authorization" } == false)

        let body = String(decoding: request.body, as: UTF8.self)
        let expected = """
            {"app":{"build":"7","version":"1.0"},"context":{"app_state":"background","location_accuracy":"full",\
            "location_authorization":"always"},"data":{"altitude_m":112.5,"horizontal_accuracy_m":12,\
            "latitude":54.6872,"longitude":25.2797,"speed_accuracy_mps":0.5,"speed_mps":1.2,"trigger":"standard",\
            "vertical_accuracy_m":4},"device":{"category":"phone"},"device_label":"test phone",\
            "event_id":"6f9619ff-8b86-d011-b42d-00cf4fc964ff","installation_id":"install-1",\
            "occurred_at":"2026-12-15T17:45:01.004809Z","os":{"name":"iOS","version":"26.0"},\
            "recorded_at":"2026-12-15T17:45:03.504809Z","schema":"pulse-ios-exporter/event","schema_version":1,\
            "sequence":42,"type":"location.sample"}
            """
        #expect(body == expected)
    }

    @Test func geocodedOriginalEventIdIsLowercaseLikeEventId() throws {
        let original = UUID(uuidString: "41834C2A-37C9-4B72-8753-2D04F9D19D5F")!
        let payload = GeocodedPayload(
            originalEventId: original, originalEventType: "location.sample", originalOccurredAt: Date(timeIntervalSince1970: 1_797_000_000),
            sourceLatitude: 54.9, sourceLongitude: 23.8, sourceHorizontalAccuracyM: 5, completedAt: Date(timeIntervalSince1970: 1_797_000_001),
            provider: "apple.mapkit.reverse_geocoding", locale: nil, cacheStatus: "miss", place: nil, resultCount: 0)
        let event = makeEvent(occurredAt: Date(timeIntervalSince1970: 1_797_000_001), type: .locationGeocoded(payload))
        let body = String(decoding: try PulseEventAdapter.prepare(event, destination: testDestination).body, as: UTF8.self)
        #expect(body.contains(#""original_event_id":"41834c2a-37c9-4b72-8753-2d04f9d19d5f""#))
        // Internal storage still round-trips to the same UUID.
        let decoded = try JSONDecoder().decode(GeocodedPayload.self, from: JSONEncoder().encode(payload))
        #expect(decoded.originalEventId == original)
    }

    @Test func zoneIdIsLowercaseLikeEventId() throws {
        let zone = UUID(uuidString: "9E1B5D7A-0C3F-4A8B-9D2E-6F7A8B9C0D1E")!
        let payload = ZoneTransitionPayload(
            zoneId: zone, zoneName: "Home", transition: "enter", centerLatitude: 54.9, centerLongitude: 23.8,
            radiusM: 150, previousState: "outside")
        let event = makeEvent(occurredAt: Date(timeIntervalSince1970: 1_797_000_000), type: .zoneTransition(payload))
        let body = String(decoding: try PulseEventAdapter.prepare(event, destination: testDestination).body, as: UTF8.self)
        #expect(body.contains(#""zone_id":"9e1b5d7a-0c3f-4a8b-9d2e-6f7a8b9c0d1e""#))
        #expect(body.contains(#""zone_name":"Home""#))
        #expect(body.contains(#""previous_state":"outside""#))
        // Storage round-trips, and older uppercase payloads still decode.
        #expect(try JSONDecoder().decode(ZoneTransitionPayload.self, from: JSONEncoder().encode(payload)) == payload)
    }

    @Test func networkPathKeysAreReadable() throws {
        let payload = NetworkPathPayload(
            status: "satisfied", interfaces: ["wifi"], isExpensive: false, isConstrained: false, supportsIPv4: true,
            supportsIPv6: false)
        let event = makeEvent(occurredAt: Date(timeIntervalSince1970: 1_797_000_000), type: .networkPath(payload))
        let body = String(decoding: try PulseEventAdapter.prepare(event, destination: testDestination).body, as: UTF8.self)
        #expect(body.contains(#""supports_ipv4":true"#))
        #expect(body.contains(#""supports_ipv6":false"#))
        #expect(!body.contains("i_pv"))
    }

    @Test func barometerAttachmentCarriesItsOwnTimeAndUnitsInKeys() throws {
        guard case .locationSample(var sample) = sampleLocation() else { Issue.record("not a sample"); return }
        let observed = Date(timeIntervalSince1970: 1_797_356_700)
        sample.barometer = AttachedBarometer(
            pressureKpa: 101.325, relativeAltitudeM: -2.5, relativeSessionStartedAt: observed.addingTimeInterval(-600),
            absoluteAltitudeM: 31.2, absoluteAltitudeAccuracyM: 3, absoluteAltitudePrecisionM: 0.5, observedAt: observed,
            ageS: 0.4)
        let event = makeEvent(occurredAt: observed.addingTimeInterval(0.4), type: .locationSample(sample))
        let body = String(decoding: try PulseEventAdapter.prepare(event, destination: testDestination).body, as: UTF8.self)
        #expect(body.contains(#""barometer":{"absolute_altitude_accuracy_m":3,"absolute_altitude_m":31.2,"absolute_altitude_precision_m":0.5,"age_s":0.4,"observed_at":"2026-12-15T17:45:00.000000Z","pressure_kpa":101.325,"relative_altitude_m":-2.5,"relative_session_started_at":"2026-12-15T17:35:00.000000Z"}"#))
    }

    @Test func unavailableMeasurementsAreOmittedNotZero() throws {
        let payload = LocationSamplePayload(
            trigger: "standard", latitude: 1, longitude: 2, horizontalAccuracyM: 65,
            unavailable: ["altitude": "invalid_vertical_accuracy", "speed": "invalid_speed_accuracy"])
        let event = makeEvent(occurredAt: Date(), type: .locationSample(payload))
        let json = try PulseEventAdapter.prepare(event, destination: testDestination).wireJSON
        let data = try #require(json["data"] as? [String: Any])
        #expect(data["altitude_m"] == nil)
        #expect(data["speed_mps"] == nil)
        #expect(data["course_deg"] == nil)
        #expect((data["unavailable"] as? [String: String])?["altitude"] == "invalid_vertical_accuracy")

        let battery = makeEvent(occurredAt: Date(), type: .deviceBattery(BatteryPayload(levelPercent: nil, state: .unknown)))
        let batteryData = try #require(
            try PulseEventAdapter.prepare(battery, destination: testDestination).wireJSON["data"] as? [String: Any])
        #expect(batteryData["level_percent"] == nil)
        #expect(batteryData["state"] as? String == "unknown")
    }

    @Test func storageRoundTripPreservesEverything() throws {
        let occurred = Date(timeIntervalSince1970: 1_797_356_701.123456)
        let geocoded = EventPayload.locationGeocoded(
            GeocodedPayload(
                originalEventId: UUID(), originalEventType: "location.sample", originalOccurredAt: occurred,
                sourceLatitude: 1, sourceLongitude: 2, sourceHorizontalAccuracyM: 10,
                completedAt: occurred.addingTimeInterval(3), provider: "apple.mapkit.reverse_geocoding", locale: "lt_LT",
                cacheStatus: "miss", place: GeocodedPlace(name: "Katedros aikštė", locality: "Vilnius", regionCode: "LT"),
                resultCount: 1))
        for payload in [sampleLocation(), geocoded, .zoneTransition(
            ZoneTransitionPayload(zoneId: UUID(), zoneName: "Home", transition: "enter", centerLatitude: 1, centerLongitude: 2, radiusM: 150, previousState: "outside"))]
        {
            var event = makeEvent(occurredAt: occurred, type: payload)
            event.sequence = 9
            let decoded = try TelemetryEvent.decodeStored(try event.encodedForStorage())
            #expect(decoded == event)
            #expect(WireTime.micros(decoded.occurredAt) == WireTime.micros(occurred))
        }
    }

    @Test func everyEventTypeHasADistinctCeType() {
        let types = Set(EventType.allCases.map(PulseEventAdapter.ceType))
        #expect(types.count == EventType.allCases.count)
        #expect(types.allSatisfy { $0.hasPrefix("iosexporter.") && $0.hasSuffix(".v1") })
    }
}

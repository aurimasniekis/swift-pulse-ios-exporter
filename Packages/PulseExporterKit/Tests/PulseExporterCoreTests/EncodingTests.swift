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

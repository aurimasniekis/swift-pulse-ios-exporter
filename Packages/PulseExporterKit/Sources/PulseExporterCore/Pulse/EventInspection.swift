import Foundation

/// Helpers for showing an event to the user exactly as it is (or was) sent.
public enum EventInspection {
    /// The wire body pretty-printed with sorted keys. Same content as the bytes sent to the server, laid out for
    /// reading; nil only if the body cannot be produced.
    public static func prettyWireJSON(_ event: TelemetryEvent) -> String? {
        guard let body = try? PulseEventAdapter.wireBody(event) else { return nil }
        return prettyJSON(body)
    }

    public static func prettyJSON(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
            let pretty = try? JSONSerialization.data(
                withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: pretty, as: UTF8.self)
    }

    /// The non-secret headers sent with the event (the credential header is added by the transport and never shown).
    public static func headers(_ event: TelemetryEvent) -> [(name: String, value: String)] {
        [
            ("Ce-Type", PulseEventAdapter.ceType(event.type)),
            ("Ce-Source", PulseEventAdapter.ceSource),
            ("Idempotency-Key", PulseEventAdapter.idempotencyKey(event.id)),
            ("Content-Type", "application/json"),
        ]
    }
}

/// A place on the map that an event is about.
public struct EventMapPoint: Sendable, Equatable {
    public var latitude: Double
    public var longitude: Double
    /// Accuracy circle or zone radius.
    public var radiusM: Double?

    public init(latitude: Double, longitude: Double, radiusM: Double?) {
        self.latitude = latitude
        self.longitude = longitude
        self.radiusM = radiusM
    }
}

extension EventPayload {
    /// Where on a map this event belongs, for location-related events.
    public var mapPoint: EventMapPoint? {
        switch self {
        case .locationSample(let p): EventMapPoint(latitude: p.latitude, longitude: p.longitude, radiusM: p.horizontalAccuracyM)
        case .locationVisit(let p): EventMapPoint(latitude: p.latitude, longitude: p.longitude, radiusM: p.horizontalAccuracyM)
        case .locationGeocoded(let p):
            EventMapPoint(latitude: p.sourceLatitude, longitude: p.sourceLongitude, radiusM: p.sourceHorizontalAccuracyM)
        case .zoneTransition(let p): EventMapPoint(latitude: p.centerLatitude, longitude: p.centerLongitude, radiusM: p.radiusM)
        default: nil
        }
    }
}

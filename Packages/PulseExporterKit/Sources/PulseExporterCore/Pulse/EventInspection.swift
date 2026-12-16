import Foundation

/// Helpers for showing an event to the user exactly as it is (or was) sent.
public enum EventInspection {
    /// The wire body pretty-printed with sorted keys. Same content as the bytes sent to the server, laid out for
    /// reading; nil only if the body cannot be produced.
    public static func prettyWireJSON(_ event: TelemetryEvent) -> String? {
        guard let body = try? PulseEventAdapter.wireBody(event) else { return nil }
        return prettyJSON(body)
    }

    /// Re-indents JSON without parsing values, so every number and string is shown exactly as sent (re-serializing
    /// would print `54.68566` as `54.685659999999999`). Key order is kept; the wire body is already sorted. Returns nil
    /// for invalid JSON.
    public static func prettyJSON(_ data: Data) -> String? {
        guard (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil else { return nil }
        let bytes = Array(String(decoding: data, as: UTF8.self))
        var out = ""
        var depth = 0
        var inString = false
        var escaped = false
        func newline() { out += "\n" + String(repeating: "  ", count: depth) }
        var i = 0
        while i < bytes.count {
            let ch = bytes[i]
            defer { i += 1 }
            if inString {
                out.append(ch)
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"":
                inString = true
                out.append(ch)
            case "{", "[":
                // Keep empty containers on one line.
                var j = i + 1
                while j < bytes.count, bytes[j].isWhitespace { j += 1 }
                if j < bytes.count, bytes[j] == (ch == "{" ? "}" : "]") {
                    out.append(ch)
                    out.append(bytes[j])
                    i = j
                } else {
                    out.append(ch)
                    depth += 1
                    newline()
                }
            case "}", "]":
                depth -= 1
                newline()
                out.append(ch)
            case ",":
                out.append(ch)
                newline()
            case ":":
                out += " : "
            case " ", "\n", "\r", "\t":
                break
            default:
                out.append(ch)
            }
        }
        return out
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

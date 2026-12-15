import Foundation

/// Timestamp encoding used everywhere an instant leaves the process or is persisted.
///
/// Format: RFC 3339, always UTC (`Z`), always exactly six fractional digits (microseconds),
/// e.g. `2026-12-15T18:45:01.004809Z`. Persisted ordering keys use the same instant as an
/// `Int64` count of microseconds since the Unix epoch, so the string and the integer round-trip.
///
/// Microseconds are finer than any Apple sensor timestamp we record (`Date` is a `Double`
/// with sub-microsecond resolution for contemporary dates) and are parsed by every mainstream
/// RFC 3339 implementation, including Go's `time.RFC3339Nano` used by Pulse.
public enum WireTime {
    /// Microseconds since 1970-01-01T00:00:00Z, rounded to the nearest microsecond.
    public static func micros(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
    }

    public static func date(micros: Int64) -> Date {
        Date(timeIntervalSince1970: Double(micros) / 1_000_000)
    }

    public static func format(_ date: Date) -> String {
        format(micros: micros(date))
    }

    public static func format(micros: Int64) -> String {
        // Floor division so instants before 1970 still produce a non-negative fraction.
        var seconds = micros / 1_000_000
        var fraction = micros % 1_000_000
        if fraction < 0 {
            fraction += 1_000_000
            seconds -= 1
        }
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        let c = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%06dZ",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0, Int(fraction)
        )
    }

    /// Parses RFC 3339 timestamps with an optional fraction of any length (truncated to
    /// microseconds) and a `Z` or numeric offset.
    public static func parse(_ string: String) -> Date? {
        guard let micros = parseMicros(string) else { return nil }
        return date(micros: micros)
    }

    public static func parseMicros(_ string: String) -> Int64? {
        // Split off the fraction (if any) so the whole-second part can use ISO8601FormatStyle.
        guard let tIndex = string.firstIndex(of: "T") else { return nil }
        let timePart = string[tIndex...]
        var fractionMicros: Int64 = 0
        var whole = string
        if let dot = timePart.firstIndex(of: ".") {
            let afterDot = string[string.index(after: dot)...]
            let digits = afterDot.prefix(while: { $0.isASCII && $0.isNumber })
            guard !digits.isEmpty else { return nil }
            let suffix = afterDot.dropFirst(digits.count)
            let padded = (String(digits.prefix(6)) + String(repeating: "0", count: max(0, 6 - digits.count)))
            guard let value = Int64(padded) else { return nil }
            fractionMicros = value
            whole = String(string[..<dot]) + suffix
        }
        guard let base = try? Date(whole, strategy: Date.ISO8601FormatStyle(timeZone: .gmt)) else {
            return nil
        }
        return Int64(base.timeIntervalSince1970.rounded()) * 1_000_000 + fractionMicros
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()
}

/// Shared JSON coders.
///
/// - The **wire** encoder (snake_case keys, sorted for deterministic bodies) produces what is sent to Pulse.
/// - The **storage** coders (Swift property names, no key conversion) persist the internal event schema. They are
///   deliberately separate so dictionary keys and acronyms never get mangled by a round trip through key conversion.
/// All of them encode dates with `WireTime`.
public enum TelemetryJSON {
    public static func wireEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = dateEncoding
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func storageEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = dateEncoding
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func storageDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let date = WireTime.parse(string) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid RFC 3339 timestamp")
            }
            return date
        }
        return decoder
    }

    private static var dateEncoding: JSONEncoder.DateEncodingStrategy {
        .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(WireTime.format(date))
        }
    }
}

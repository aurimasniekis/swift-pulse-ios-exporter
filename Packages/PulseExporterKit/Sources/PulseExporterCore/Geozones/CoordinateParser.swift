import Foundation

/// Reads a coordinate typed or pasted by the user, so a zone can be placed without a search request.
///
/// Accepted forms (decimal degrees):
/// - `54.6872, 25.2797`, `54.6872 25.2797`, `54.6872;25.2797`
/// - hemisphere letters, before or after the number, with or without `°`: `54.6872° N, 25.2797° E`, `S33.86 E151.21`
/// - map links that carry a coordinate pair: `…?ll=54.68,25.27`, `…?q=54.68,25.27`, `…/@54.68,25.27,15z`
///
/// Anything ambiguous (one number, three numbers, out-of-range values) returns nil rather than a guess.
public enum CoordinateParser {
    public static func parse(_ text: String) -> Coordinate? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2_000 else { return nil }
        if let fromLink = linkPair(trimmed) { return fromLink }
        return plainPair(trimmed)
    }

    private static let number = #"[+-]?\d{1,3}(?:\.\d+)?"#

    /// `ll=`, `q=`, `query=`, `daddr=`, `sll=` parameters or an `@lat,lon` path segment.
    private static func linkPair(_ text: String) -> Coordinate? {
        guard text.contains("://") || text.hasPrefix("maps.") else { return nil }
        let pattern = #"(?:[?&](?:ll|q|query|daddr|sll|center)=|/@)("# + number + #")(?:,|%2C)\s*("# + number + ")"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let latRange = Range(match.range(at: 1), in: text), let lonRange = Range(match.range(at: 2), in: text),
            let lat = Double(text[latRange]), let lon = Double(text[lonRange])
        else { return nil }
        return validated(lat, lon)
    }

    private static func plainPair(_ text: String) -> Coordinate? {
        let hemisphere = #"\s*°?\s*([NSEW])?"#
        let part = #"([NSEW])?\s*("# + number + ")" + hemisphere
        let pattern = "^" + part + #"\s*[,;\s]\s*"# + part + "$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        func group(_ i: Int) -> String? {
            Range(match.range(at: i), in: text).map { String(text[$0]).uppercased() }
        }
        guard var first = group(2).flatMap(Double.init), var second = group(5).flatMap(Double.init) else { return nil }
        let firstLetter = group(1) ?? group(3)
        let secondLetter = group(4) ?? group(6)
        // Both numbers may carry a hemisphere; with letters, longitude-first input (E…, N…) is reordered.
        if let a = firstLetter, let b = secondLetter {
            guard Set([a, b]).count == 2 else { return nil }
            if a == "E" || a == "W" {
                guard b == "N" || b == "S" else { return nil }
                swap(&first, &second)
                return validated(apply(b, first), apply(a, second))
            }
            guard b == "E" || b == "W" else { return nil }
            return validated(apply(a, first), apply(b, second))
        }
        guard firstLetter == nil, secondLetter == nil else { return nil }
        return validated(first, second)
    }

    private static func apply(_ hemisphere: String, _ value: Double) -> Double {
        hemisphere == "S" || hemisphere == "W" ? -abs(value) : value
    }

    private static func validated(_ lat: Double, _ lon: Double) -> Coordinate? {
        let c = Coordinate(latitude: lat, longitude: lon)
        guard (-90...90).contains(lat), (-180...180).contains(lon), c.isValid else { return nil }
        return c
    }
}

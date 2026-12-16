import Foundation
import Testing

@testable import PulseExporterCore

@Suite("Coordinate parsing")
struct CoordinateParserTests {
    func parsed(_ text: String) -> [Double]? {
        CoordinateParser.parse(text).map { [$0.latitude, $0.longitude] }
    }

    @Test func plainPairs() {
        #expect(parsed("54.6872, 25.2797") == [54.6872, 25.2797])
        #expect(parsed("  54.6872 25.2797 ") == [54.6872, 25.2797])
        #expect(parsed("54.6872;25.2797") == [54.6872, 25.2797])
        #expect(parsed("-33.8568, 151.2153") == [-33.8568, 151.2153])
        #expect(parsed("+40.7,-74") == [40.7, -74])
    }

    @Test func hemisphereLetters() {
        #expect(parsed("54.6872° N, 25.2797° E") == [54.6872, 25.2797])
        #expect(parsed("33.8568S 151.2153E") == [-33.8568, 151.2153])
        #expect(parsed("N40.7128 W74.0060") == [40.7128, -74.006])
        #expect(parsed("74.0060 W, 40.7128 N") == [40.7128, -74.006], "longitude first is reordered")
    }

    @Test func mapLinks() {
        #expect(parsed("https://maps.apple.com/?ll=54.6872,25.2797&z=16") == [54.6872, 25.2797])
        #expect(parsed("https://maps.apple.com/?q=Cathedral&ll=54.6872,25.2797") == [54.6872, 25.2797])
        #expect(parsed("https://www.google.com/maps/@54.6872,25.2797,17z") == [54.6872, 25.2797])
        #expect(parsed("https://www.google.com/maps?q=54.6872%2C25.2797") == [54.6872, 25.2797])
    }

    @Test func ambiguousOrInvalidInputIsRefused() {
        #expect(parsed("") == nil)
        #expect(parsed("Cathedral Square") == nil)
        #expect(parsed("54.6872") == nil)
        #expect(parsed("54.6872, 25.2797, 112") == nil)
        #expect(parsed("95, 25") == nil, "latitude out of range")
        #expect(parsed("54, 190") == nil, "longitude out of range")
        #expect(parsed("54 N, 25 N") == nil, "two latitudes")
        #expect(parsed("54 N, 25") == nil, "one letter only")
        #expect(parsed("https://example.com/page") == nil)
    }
}

import Foundation
import Testing
@testable import PulseExporterCore

@Suite("Event inspection")
struct EventInspectionTests {
    let occurred = Date(timeIntervalSince1970: 1_797_356_701.004809)

    @Test func prettyJSONHasTheSameContentAsTheWireBody() throws {
        let event = makeEvent(occurredAt: occurred, type: sampleLocation())
        let pretty = try #require(EventInspection.prettyWireJSON(event))
        let wire = try PulseEventAdapter.wireBody(event)
        let a = try JSONSerialization.jsonObject(with: Data(pretty.utf8)) as? NSDictionary
        let b = try JSONSerialization.jsonObject(with: wire) as? NSDictionary
        #expect(a == b)
        #expect(pretty.contains("\n"))
        #expect(pretty.contains(#""occurred_at" : "2026-12-15T17:45:01.004809Z""#))
    }

    @Test func prettyJSONKeepsNumbersAndStringsExactlyAsSent() throws {
        let raw = #"{"a":[],"b":{},"c":[1,2.5,{"d":"x, {y}: \"z\""}],"lat":54.68566,"n":null,"t":true}"#
        let pretty = try #require(EventInspection.prettyJSON(Data(raw.utf8)))
        #expect(pretty == """
            {
              "a" : [],
              "b" : {},
              "c" : [
                1,
                2.5,
                {
                  "d" : "x, {y}: \\"z\\""
                }
              ],
              "lat" : 54.68566,
              "n" : null,
              "t" : true
            }
            """)
        #expect(EventInspection.prettyJSON(Data("{not json".utf8)) == nil)
    }

    @Test func headersNeverIncludeACredential() {
        let event = makeEvent(occurredAt: occurred)
        let names = EventInspection.headers(event).map { $0.name.lowercased() }
        #expect(names.contains("idempotency-key"))
        #expect(!names.contains("authorization"))
    }

    @Test func locationEventsHaveAMapPointOthersDoNot() {
        #expect(sampleLocation().mapPoint == EventMapPoint(latitude: 54.6872, longitude: 25.2797, radiusM: 12))
        #expect(EventPayload.deviceBattery(BatteryPayload(levelPercent: 50, state: .unplugged)).mapPoint == nil)
    }
}

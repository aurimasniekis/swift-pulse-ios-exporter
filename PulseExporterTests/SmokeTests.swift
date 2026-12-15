import Testing
@testable import PulseExporter

struct SmokeTests {
    @Test func hostLoads() { #expect(Bool(true)) }
}

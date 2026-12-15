import HealthKit
import PulseExporterCore
import Testing

@testable import PulseExporter

/// The catalog is generated from header comments; these check it against HealthKit itself on iOS.
@Suite("Health catalog on iOS")
struct HealthCatalogTests {
    @Test func everyQuantityUnitParsesAndMatchesItsType() throws {
        for type in HealthCatalog.all {
            guard case .quantity(let unitString, _, _) = type.kind else { continue }
            let quantityType = try #require(
                HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: type.identifier)),
                "\(type.identifier) unknown on this iOS")
            #expect(quantityType.is(compatibleWith: HKUnit(from: unitString)), "\(type.identifier) \(unitString)")
            // The header's aggregation comment matches HealthKit's own.
            guard case .quantity(_, _, let cumulative) = type.kind else { continue }
            #expect((quantityType.aggregationStyle == .cumulative) == cumulative, "\(type.identifier)")
        }
    }

    @Test func everyTypeIsSupportedOnTheBuildSDK() {
        let unsupported = HealthCatalog.all.filter { !HealthProvider.isSupported($0) }.map(\.identifier)
        #expect(unsupported.isEmpty, "\(unsupported)")
    }
}

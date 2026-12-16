import CoreLocation
import CoreMotion
import MapKit
import PulseExporterCore
import Testing
import UIKit

@testable import PulseExporter

@Suite("Platform mapping")
struct PlatformMappingTests {
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func fullLocationIsMappedWithoutLoss() {
        let location = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 54.6872, longitude: 25.2797), altitude: 112, horizontalAccuracy: 8,
            verticalAccuracy: 4, course: 90, courseAccuracy: 5, speed: 13.4, speedAccuracy: 0.8, timestamp: date)
        let p = PlatformMapping.sample(location, trigger: "standard")
        #expect(p.latitude == 54.6872)
        #expect(p.horizontalAccuracyM == 8)
        #expect(p.altitudeM == 112)
        #expect(p.verticalAccuracyM == 4)
        #expect(p.speedMps == 13.4)
        #expect(p.speedAccuracyMps == 0.8)
        #expect(p.courseDeg == 90)
        #expect(p.unavailable?["altitude"] == nil)
        #expect(p.trigger == "standard")
    }

    @Test func invalidMeasurementsAreOmittedNotZeroed() {
        let location = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 54.6872, longitude: 25.2797), altitude: 0, horizontalAccuracy: 65,
            verticalAccuracy: -1, course: -1, courseAccuracy: -1, speed: -1, speedAccuracy: -1, timestamp: date)
        let p = PlatformMapping.sample(location, trigger: "significant_change")
        #expect(p.altitudeM == nil)
        #expect(p.speedMps == nil)
        #expect(p.courseDeg == nil)
        #expect(p.unavailable?["altitude"] == "invalid_vertical_accuracy")
        #expect(p.unavailable?["speed"] == "not_available")
        let reading = PlatformMapping.reading(location, trigger: "significant_change")
        #expect(reading.speedMps == nil)
        #expect(reading.timestamp == date)
    }

    @Test func authorizationAndCapabilityMapping() {
        #expect(PlatformMapping.authorizationCode(.authorizedAlways) == "always")
        #expect(PlatformMapping.authorizationCode(.authorizedWhenInUse) == "when_in_use")
        #expect(PlatformMapping.accuracyCode(.reducedAccuracy) == "reduced")
        #expect(PlatformMapping.locationCapability(.denied, servicesEnabled: true) == .denied)
        #expect(PlatformMapping.locationCapability(.authorizedAlways, servicesEnabled: false).isUsable == false)
        #expect(PlatformMapping.backgroundLocationCapability(.authorizedWhenInUse, wanted: true) != .enabled)
        #expect(PlatformMapping.backgroundLocationCapability(.authorizedAlways, wanted: true) == .enabled)
        #expect(PlatformMapping.motionCapability(available: false, status: .authorized, wanted: true) != .enabled)
        #expect(PlatformMapping.motionCapability(available: true, status: .notDetermined, wanted: false) == .availableDisabled)
    }

    @Test func deviceMapping() {
        #expect(PlatformMapping.batteryPercent(-1) == nil)
        #expect(PlatformMapping.batteryPercent(0.425) == 43)
        #expect(PlatformMapping.chargeState(.full) == .full)
        #expect(PlatformMapping.thermal(.serious) == .serious)
        #expect(PlatformMapping.deviceCategory(.pad) == .pad)
        #expect(PlatformMapping.desiredAccuracy(.best) == kCLLocationAccuracyBest)
        #expect(PlatformMapping.activityType(.automotive) == .automotiveNavigation)
    }

    @Test func zoneStatesFromCLMonitor() {
        #expect(GeozoneMonitor.zoneState(.satisfied) == .inside)
        #expect(GeozoneMonitor.zoneState(.unsatisfied) == .outside)
        #expect(GeozoneMonitor.zoneState(.unknown) == .unknown)
    }

    @Test func geocoderErrorsMapToCoordinatorCategories() {
        let throttled = NSError(domain: MKError.errorDomain, code: Int(MKError.loadingThrottled.rawValue))
        #expect(MapKitReverseGeocoder.map(throttled) == .throttled)
        #expect(MapKitReverseGeocoder.map(URLError(.notConnectedToInternet)) == .offline)
        if case .failed = MapKitReverseGeocoder.map(NSError(domain: "x", code: 1)) {} else { Issue.record("expected failed") }
    }

    @Test func mapItemWithoutAddressDoesNotInventComponents() {
        let item = MKMapItem(location: CLLocation(latitude: 54.6872, longitude: 25.2797), address: nil)
        item.name = "Somewhere"
        let place = MapKitReverseGeocoder.place(from: item)
        #expect(place.name == "Somewhere")
        #expect(place.fullAddress == nil)
        #expect(place.locality == nil)
    }

    @Test func placeSearchResultsKeepNameAndCoordinate() {
        let item = MKMapItem(location: CLLocation(latitude: 54.6811, longitude: 25.2875), address: nil)
        item.name = "Old Town Hall"
        let result = PlaceSearch.result(from: item)
        #expect(result?.name == "Old Town Hall")
        #expect(result?.coordinate == Coordinate(latitude: 54.6811, longitude: 25.2875))
        #expect(result?.subtitle == nil, "no address, so no subtitle")
    }

    @Test func pointsOfInterestKeepNameCategoryAndCoordinate() {
        let item = MKMapItem(location: CLLocation(latitude: 54.6873, longitude: 25.2798), address: nil)
        item.name = "  Caffeine  "
        item.pointOfInterestCategory = .publicTransport
        let place = MapKitReverseGeocoder.nearby(from: item)
        #expect(place?.name == "Caffeine")
        #expect(place?.category == "public_transport")
        #expect(place?.latitude == 54.6873)
        let unnamed = MKMapItem(location: CLLocation(latitude: 54.6873, longitude: 25.2798), address: nil)
        #expect(MapKitReverseGeocoder.nearby(from: unnamed) == nil, "places without a name are dropped")
        #expect(MapKitReverseGeocoder.category(MKPointOfInterestCategory.evCharger.rawValue) == "ev_charger")
        #expect(MapKitReverseGeocoder.category(MKPointOfInterestCategory.atm.rawValue) == "atm")
        #expect(MapKitReverseGeocoder.category(MKPointOfInterestCategory.rvPark.rawValue) == "rv_park")
        #expect(MapKitReverseGeocoder.category(MKPointOfInterestCategory.cafe.rawValue) == "cafe")
    }
}

@Suite("Keychain", .serialized)
struct KeychainTests {
    @Test func roundTripUpdateAndDelete() throws {
        let store = KeychainSecretStore(service: "pulse-exporter-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        // Unsigned simulator builds (CODE_SIGNING_ALLOWED=NO, as in CI) have no keychain entitlement:
        // errSecMissingEntitlement (-34018). Nothing to verify there; signed builds run the full test.
        do {
            try store.write("probe")
        } catch .unexpected(let status) where status == -34018 {
            return
        }
        try store.delete()
        #expect(try store.read() == nil)
        try store.write("Bearer pulse_abcd1234_one")
        #expect(try store.read() == "Bearer pulse_abcd1234_one")
        try store.write("Bearer pulse_abcd1234_two")
        #expect(try store.read() == "Bearer pulse_abcd1234_two")
        try store.delete()
        #expect(try store.read() == nil)
        try store.delete()  // idempotent
    }
}

@Suite("App model (UI-testing configuration)")
@MainActor
struct AppModelTests {
    @Test func savingEndpointRejectsUnsafeInputAndStoresSecretSeparately() async {
        let model = AppModel(launch: LaunchConfiguration(uiTesting: true, skipOnboarding: true, seedDemoData: false))
        await model.start()
        let bad = await model.saveEndpoint(url: "http://pulse.example.com/x", headerName: "Authorization", allowInsecureLocalHTTP: false, credential: "Bearer x")
        #expect(bad.contains { $0.severity == .error })
        #expect(model.settings.endpoint.url.isEmpty, "nothing saved on error")

        let ok = await model.saveEndpoint(
            url: "https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.test", headerName: "Authorization",
            allowInsecureLocalHTTP: false, credential: "Bearer pulse_abcd1234_secret")
        #expect(!ok.contains { $0.severity == .error })
        #expect(model.credentialConfigured)
        #expect(model.currentFingerprint != nil)
        #expect(!model.settings.endpoint.url.contains("secret"))
        let encoded = String(decoding: (try? JSONEncoder().encode(model.settings)) ?? Data(), as: UTF8.self)
        #expect(!encoded.contains("pulse_abcd1234_secret"), "the credential never goes into settings")
    }

    @Test func eventsRecordedBeforeConfigurationAreNotSentSilently() async throws {
        let model = AppModel(launch: LaunchConfiguration(uiTesting: true, skipOnboarding: true, seedDemoData: false))
        await model.start()
        await model.record(.devicePowerMode(PowerModePayload(lowPowerModeEnabled: true)))
        await model.saveEndpoint(
            url: "https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.test", headerName: "Authorization",
            allowInsecureLocalHTTP: false, credential: "Bearer pulse_abcd1234_secret")
        await model.refreshStats()
        #expect(model.queue.unboundCount == 1)
        await model.sendUnboundToCurrentEndpoint()
        for _ in 0..<50 where model.queue.pendingCount > 0 {
            try await Task.sleep(for: .milliseconds(100))
            await model.refreshStats()
        }
        #expect(model.queue.pendingCount == 0)
    }
}

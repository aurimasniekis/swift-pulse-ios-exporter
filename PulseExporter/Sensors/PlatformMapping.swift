import CoreLocation
import CoreMotion
import Foundation
import PulseExporterCore
import UIKit

/// Pure conversions from Apple framework types to the platform-neutral core model.
/// Kept free of side effects so they are covered by hosted unit tests.
nonisolated enum PlatformMapping {
    // MARK: Location

    /// Converts a `CLLocation` into a payload. Values Core Location marks invalid (negative accuracies) are omitted,
    /// with the reason recorded in `unavailable`, instead of being sent as zeros.
    static func sample(_ location: CLLocation, trigger: String, cachedAddress: AttachedAddress? = nil) -> LocationSamplePayload {
        var unavailable: UnavailableReasons = [:]
        let verticalValid = location.verticalAccuracy >= 0
        if !verticalValid { unavailable["altitude"] = "invalid_vertical_accuracy" }
        let speedValid = location.speed >= 0 && location.speedAccuracy >= 0
        if !speedValid { unavailable["speed"] = "not_available" }
        let courseValid = location.course >= 0 && location.courseAccuracy >= 0
        if !courseValid { unavailable["course"] = "not_available" }
        if location.floor == nil { unavailable["floor"] = "not_available" }
        let source = location.sourceInformation
        return LocationSamplePayload(
            trigger: trigger,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            horizontalAccuracyM: location.horizontalAccuracy,
            altitudeM: verticalValid ? location.altitude : nil,
            ellipsoidalAltitudeM: verticalValid ? location.ellipsoidalAltitude : nil,
            verticalAccuracyM: verticalValid ? location.verticalAccuracy : nil,
            speedMps: speedValid ? location.speed : nil,
            speedAccuracyMps: speedValid ? location.speedAccuracy : nil,
            courseDeg: courseValid ? location.course : nil,
            courseAccuracyDeg: courseValid ? location.courseAccuracy : nil,
            floor: location.floor?.level,
            simulatedBySoftware: source?.isSimulatedBySoftware,
            producedByAccessory: source?.isProducedByAccessory,
            cachedAddress: cachedAddress,
            unavailable: unavailable.isEmpty ? nil : unavailable)
    }

    static func reading(_ location: CLLocation, trigger: String) -> LocationReading {
        LocationReading(
            coordinate: Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
            horizontalAccuracyM: location.horizontalAccuracy, timestamp: location.timestamp,
            speedMps: location.speed >= 0 ? location.speed : nil,
            speedAccuracyMps: location.speedAccuracy >= 0 ? location.speedAccuracy : nil, trigger: trigger)
    }

    /// `CLVisit` uses `distantPast` / `distantFuture` for unknown arrival / departure: those become absent.
    static func visit(_ visit: CLVisit) -> VisitPayload {
        let arrival = visit.arrivalDate == .distantPast ? nil : visit.arrivalDate
        let departure = visit.departureDate == .distantFuture ? nil : visit.departureDate
        var unavailable: UnavailableReasons = [:]
        if arrival == nil { unavailable["arrived_at"] = "unknown" }
        if departure == nil { unavailable["departed_at"] = "not_departed_yet" }
        return VisitPayload(
            kind: departure == nil ? "arrival" : "departure", latitude: visit.coordinate.latitude,
            longitude: visit.coordinate.longitude, horizontalAccuracyM: visit.horizontalAccuracy, arrivedAt: arrival,
            departedAt: departure, unavailable: unavailable.isEmpty ? nil : unavailable)
    }

    /// When a visit "occurred": its departure if known, else arrival, else when it was delivered.
    static func visitOccurredAt(_ visit: CLVisit, deliveredAt: Date) -> Date {
        if visit.departureDate != .distantFuture { return visit.departureDate }
        if visit.arrivalDate != .distantPast { return visit.arrivalDate }
        return deliveredAt
    }

    static func authorizationCode(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "not_determined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorizedAlways: "always"
        case .authorizedWhenInUse: "when_in_use"
        @unknown default: "unknown"
        }
    }

    static func accuracyCode(_ accuracy: CLAccuracyAuthorization) -> String {
        switch accuracy {
        case .fullAccuracy: "full"
        case .reducedAccuracy: "reduced"
        @unknown default: "unknown"
        }
    }

    static func desiredAccuracy(_ level: LocationAccuracyLevel) -> CLLocationAccuracy {
        switch level {
        case .best: kCLLocationAccuracyBest
        case .nearestTenMeters: kCLLocationAccuracyNearestTenMeters
        case .hundredMeters: kCLLocationAccuracyHundredMeters
        case .kilometer: kCLLocationAccuracyKilometer
        case .threeKilometers: kCLLocationAccuracyThreeKilometers
        }
    }

    static func activityType(_ hint: MovementActivityHint) -> CLActivityType {
        switch hint {
        case .other: .other
        case .automotive: .automotiveNavigation
        case .fitness: .fitness
        case .otherNavigation: .otherNavigation
        }
    }

    // MARK: Motion

    static func activities(_ a: CMMotionActivity) -> [String] {
        var out: [String] = []
        if a.stationary { out.append("stationary") }
        if a.walking { out.append("walking") }
        if a.running { out.append("running") }
        if a.cycling { out.append("cycling") }
        if a.automotive { out.append("automotive") }
        if a.unknown { out.append("unknown") }
        return out
    }

    static func confidence(_ c: CMMotionActivityConfidence) -> String {
        switch c {
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        @unknown default: "unknown"
        }
    }

    static func motionAuthorizationCode(_ s: CMAuthorizationStatus) -> String {
        switch s {
        case .notDetermined: "not_determined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorized: "authorized"
        @unknown default: "unknown"
        }
    }

    // MARK: Device

    static func chargeState(_ s: UIDevice.BatteryState) -> ChargeState {
        switch s {
        case .unknown: .unknown
        case .unplugged: .unplugged
        case .charging: .charging
        case .full: .full
        @unknown default: .unknown
        }
    }

    /// `UIDevice.batteryLevel` is -1 when unknown (monitoring off, or the simulator).
    static func batteryPercent(_ level: Float) -> Double? {
        level < 0 ? nil : (Double(level) * 100).rounded()
    }

    static func thermal(_ s: ProcessInfo.ThermalState) -> ThermalLevel {
        switch s {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .nominal
        }
    }

    static func deviceCategory(_ idiom: UIUserInterfaceIdiom) -> ProducerInfo.DeviceCategory {
        switch idiom {
        case .phone: .phone
        case .pad: .pad
        case .mac: .mac
        default: .unknown
        }
    }

    // MARK: Capabilities

    static func locationCapability(_ status: CLAuthorizationStatus, servicesEnabled: Bool) -> CapabilityState {
        guard servicesEnabled else { return .temporarilyUnavailable(reason: "Location Services are turned off in Settings.") }
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorizedAlways, .authorizedWhenInUse: return .enabled
        @unknown default: return .unsupported(reason: "Unknown authorization status")
        }
    }

    static func backgroundLocationCapability(_ status: CLAuthorizationStatus, wanted: Bool) -> CapabilityState {
        switch status {
        case .authorizedAlways: return wanted ? .enabled : .availableDisabled
        case .authorizedWhenInUse: return wanted ? .temporarilyUnavailable(reason: "Needs “Always” location access.") : .availableDisabled
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        @unknown default: return .unsupported(reason: "Unknown authorization status")
        }
    }

    static func motionCapability(available: Bool, status: CMAuthorizationStatus, wanted: Bool) -> CapabilityState {
        guard available else { return .unsupported(reason: "This device has no motion coprocessor.") }
        switch status {
        case .notDetermined: return wanted ? .notDetermined : .availableDisabled
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return wanted ? .enabled : .availableDisabled
        @unknown default: return .unsupported(reason: "Unknown authorization status")
        }
    }
}

import Foundation

// MARK: - Time

/// Wall-clock source, injected so tests control "now".
public protocol TimeSource: Sendable {
    func now() -> Date
}

public struct SystemTimeSource: TimeSource {
    public init() {}
    public func now() -> Date { Date() }
}

/// Sleeping, injected so tests can observe requested delays without waiting.
public protocol Sleeper: Sendable {
    func sleep(for duration: Duration) async throws
}

public struct TaskSleeper: Sleeper {
    public init() {}
    public func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

extension Duration {
    public var inSeconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}

// MARK: - Capabilities

/// The state of one capability, distinguishing every case the UI must explain differently.
/// An unavailable capability produces no measurements (never zeros).
public enum CapabilityState: Sendable, Equatable, Codable {
    case enabled
    case availableDisabled
    case notDetermined
    case denied
    case restricted
    case temporarilyUnavailable(reason: String)
    case unsupported(reason: String)

    public var isUsable: Bool { self == .enabled }

    public var label: String {
        switch self {
        case .enabled: "Enabled"
        case .availableDisabled: "Available, off"
        case .notDetermined: "Permission not requested"
        case .denied: "Permission denied"
        case .restricted: "Restricted"
        case .temporarilyUnavailable: "Temporarily unavailable"
        case .unsupported: "Not supported"
        }
    }

    public var detail: String? {
        switch self {
        case .temporarilyUnavailable(let reason), .unsupported(let reason): reason
        default: nil
        }
    }

    /// Whether the user can fix it (in-app toggle or system Settings).
    public var isActionable: Bool {
        switch self {
        case .availableDisabled, .notDetermined, .denied: true
        default: false
        }
    }

    /// Short machine-readable form used in diagnostics.
    public var code: String {
        switch self {
        case .enabled: "enabled"
        case .availableDisabled: "available_disabled"
        case .notDetermined: "not_determined"
        case .denied: "denied"
        case .restricted: "restricted"
        case .temporarilyUnavailable: "temporarily_unavailable"
        case .unsupported: "unsupported"
        }
    }
}

public enum Capability: String, Sendable, CaseIterable, Codable, Comparable {
    case location
    case preciseLocation = "precise_location"
    case backgroundLocation = "background_location"
    case significantChange = "significant_change"
    case visits
    case geozones
    case motionActivity = "motion_activity"
    case pedometer
    case barometer
    case health
    case battery
    case network
    case wifiInfo = "wifi_info"
    case backgroundRefresh = "background_refresh"
    case reverseGeocoding = "reverse_geocoding"

    public var title: String {
        switch self {
        case .location: "Location"
        case .preciseLocation: "Precise location"
        case .backgroundLocation: "Background location"
        case .significantChange: "Significant-change monitoring"
        case .visits: "Visits"
        case .geozones: "Geozone monitoring"
        case .motionActivity: "Motion activity"
        case .pedometer: "Pedometer"
        case .barometer: "Barometer"
        case .health: "Health (daily summary)"
        case .battery: "Battery"
        case .network: "Network path"
        case .wifiInfo: "Current Wi-Fi network"
        case .backgroundRefresh: "Background App Refresh"
        case .reverseGeocoding: "Reverse geocoding"
        }
    }

    public static func < (lhs: Capability, rhs: Capability) -> Bool {
        (allCases.firstIndex(of: lhs) ?? 0) < (allCases.firstIndex(of: rhs) ?? 0)
    }
}

public struct CapabilityMatrix: Sendable, Equatable {
    public var states: [Capability: CapabilityState]

    public init(states: [Capability: CapabilityState] = [:]) { self.states = states }

    public subscript(_ capability: Capability) -> CapabilityState {
        get { states[capability] ?? .notDetermined }
        set { states[capability] = newValue }
    }

    /// Capabilities that need attention, in display order.
    public var warnings: [(Capability, CapabilityState)] {
        states.filter { _, state in
            switch state {
            case .denied, .restricted, .temporarilyUnavailable: true
            default: false
            }
        }
        .sorted { $0.key < $1.key }
        .map { ($0.key, $0.value) }
    }
}

// MARK: - Geometry

public struct Coordinate: Sendable, Equatable, Codable, Hashable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && !(latitude == 0 && longitude == 0)
    }

    /// Great-circle distance in metres (haversine, mean Earth radius). Accurate to well under 0.5 % — enough for
    /// thresholds; never used to claim positional accuracy.
    public func distance(to other: Coordinate) -> Double {
        let r = 6_371_008.8
        let φ1 = latitude * .pi / 180
        let φ2 = other.latitude * .pi / 180
        let dφ = (other.latitude - latitude) * .pi / 180
        let dλ = (other.longitude - longitude) * .pi / 180
        let a = sin(dφ / 2) * sin(dφ / 2) + cos(φ1) * cos(φ2) * sin(dλ / 2) * sin(dλ / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// Observation with the time it was made, so freshness is always explicit.
public struct Observed<Value: Sendable & Equatable>: Sendable, Equatable {
    public var value: Value
    public var observedAt: Date

    public init(_ value: Value, at observedAt: Date) {
        self.value = value
        self.observedAt = observedAt
    }

    public func age(at now: Date) -> TimeInterval { max(0, now.timeIntervalSince(observedAt)) }
    public func isFresh(at now: Date, maxAge: TimeInterval) -> Bool { age(at: now) <= maxAge }
}

extension Observed: Codable where Value: Codable {}

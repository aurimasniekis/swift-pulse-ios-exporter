import Foundation
import Synchronization

/// All non-secret settings. Versioned and stored as one JSON document so updates are atomic.
/// Defaults are deliberately minimal: nothing is collected or sent until the user enables it.
public struct AppSettings: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version = AppSettings.currentVersion
    public var onboardingCompleted = false

    // Collection and upload are independent switches.
    public var collectionEnabled = false
    public var uploadPaused = false

    public var preset: CollectionPreset = .balanced
    public var custom = CustomLocationSettings()
    /// Collect while the app is in the background (requires Always location permission).
    public var backgroundCollection = false
    public var adaptive = AdaptiveRuleSettings()
    public var locationFilter = LocationFilterSettings()
    public var showsBackgroundLocationIndicator = true

    public var motionEnabled = false
    public var pedometerEnabled = false
    /// Attach barometer readings (pressure, relative and barometric altitude) to location samples. Off by default.
    public var barometerEnabled = false
    /// One `health.daily_summary` per finished day from HealthKit. Off by default.
    public var healthDailySummaryEnabled = false
    /// HealthKit identifiers of the selected `HealthDataType`s (identifiers this build does not know are ignored).
    public var healthMetrics: [String] = HealthCatalog.defaults.map(\.identifier).sorted()
    public var batteryEnabled = true
    public var networkEnabled = true
    public var lifecycleEnabled = true
    public var wifiEnabled = false
    public var heartbeatEnabled = true
    public var heartbeatIntervalS: Double = 900

    public var geocoding = GeocodingSettings()
    public var storage = StorageLimits()

    public var endpoint = EndpointSettings()
    public var deviceLabel: String?

    public init() {}

    public init(from decoder: any Decoder) throws {
        // Tolerate missing keys from older versions: start from defaults and overlay what is present.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var s = AppSettings()
        func read<T: Decodable>(_ key: CodingKeys, _ apply: (T) -> Void) {
            if let value = try? c.decodeIfPresent(T.self, forKey: key) { apply(value) }
        }
        read(.version) { s.version = $0 }
        read(.onboardingCompleted) { s.onboardingCompleted = $0 }
        read(.collectionEnabled) { s.collectionEnabled = $0 }
        read(.uploadPaused) { s.uploadPaused = $0 }
        read(.preset) { s.preset = $0 }
        read(.custom) { s.custom = $0 }
        read(.backgroundCollection) { s.backgroundCollection = $0 }
        read(.adaptive) { s.adaptive = $0 }
        read(.locationFilter) { s.locationFilter = $0 }
        read(.showsBackgroundLocationIndicator) { s.showsBackgroundLocationIndicator = $0 }
        read(.motionEnabled) { s.motionEnabled = $0 }
        read(.pedometerEnabled) { s.pedometerEnabled = $0 }
        read(.barometerEnabled) { s.barometerEnabled = $0 }
        read(.healthDailySummaryEnabled) { s.healthDailySummaryEnabled = $0 }
        read(.healthMetrics) { s.healthMetrics = $0 }
        read(.batteryEnabled) { s.batteryEnabled = $0 }
        read(.networkEnabled) { s.networkEnabled = $0 }
        read(.lifecycleEnabled) { s.lifecycleEnabled = $0 }
        read(.wifiEnabled) { s.wifiEnabled = $0 }
        read(.heartbeatEnabled) { s.heartbeatEnabled = $0 }
        read(.heartbeatIntervalS) { s.heartbeatIntervalS = $0 }
        read(.geocoding) { s.geocoding = $0 }
        read(.storage) { s.storage = $0 }
        read(.endpoint) { s.endpoint = $0 }
        read(.deviceLabel) { s.deviceLabel = $0 }
        self = s
    }

    private enum CodingKeys: String, CodingKey {
        case version, onboardingCompleted, collectionEnabled, uploadPaused, preset, custom, backgroundCollection,
            adaptive, locationFilter, showsBackgroundLocationIndicator, motionEnabled, pedometerEnabled, barometerEnabled, healthDailySummaryEnabled, healthMetrics, batteryEnabled,
            networkEnabled, lifecycleEnabled, wifiEnabled, heartbeatEnabled, heartbeatIntervalS, geocoding, storage,
            endpoint, deviceLabel
    }

    public var selectedHealthTypes: Set<HealthDataType> {
        get {
            let known = healthMetrics.compactMap { HealthCatalog.byIdentifier[$0] }
            // A non-empty selection that resolves to nothing comes from an older catalog: start from the defaults.
            return known.isEmpty && !healthMetrics.isEmpty ? HealthCatalog.defaults : Set(known)
        }
        set { healthMetrics = newValue.map(\.identifier).sorted() }
    }
}

/// Persistence for settings and the installation identifier.
public protocol SettingsStore: Sendable {
    func load() -> AppSettings
    func save(_ settings: AppSettings)
    /// Random, app-generated identifier. Not derived from hardware; reset by the user or by reinstalling.
    func installationId() -> String
    func resetInstallationId() -> String
}

/// `UserDefaults`-backed store. The installation id lives in the app container (not the Keychain), so it does not
/// survive a reinstall — reinstalling is a clean slate, which is the least surprising behaviour for an identifier.
public final class UserDefaultsSettingsStore: SettingsStore {
    private static let settingsKey = "settings.v1"
    private static let installationKey = "installation.id"
    // UserDefaults is documented as thread-safe.
    nonisolated(unsafe) private let defaults: UserDefaults
    private let lock = Mutex(())

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: Self.settingsKey),
            let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return settings
    }

    public func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.settingsKey)
    }

    public func installationId() -> String {
        lock.withLock { _ in
            if let id = defaults.string(forKey: Self.installationKey), UUID(uuidString: id) != nil { return id }
            let id = UUID().uuidString.lowercased()
            defaults.set(id, forKey: Self.installationKey)
            return id
        }
    }

    public func resetInstallationId() -> String {
        lock.withLock { _ in
            let id = UUID().uuidString.lowercased()
            defaults.set(id, forKey: Self.installationKey)
            return id
        }
    }
}

public final class InMemorySettingsStore: SettingsStore {
    private let state: Mutex<(AppSettings, String)>

    public init(_ settings: AppSettings = AppSettings(), installationId: String = UUID().uuidString.lowercased()) {
        state = Mutex((settings, installationId))
    }

    public func load() -> AppSettings { state.withLock { $0.0 } }
    public func save(_ settings: AppSettings) { state.withLock { $0.0 = settings } }
    public func installationId() -> String { state.withLock { $0.1 } }
    public func resetInstallationId() -> String {
        state.withLock {
            $0.1 = UUID().uuidString.lowercased()
            return $0.1
        }
    }
}

// MARK: - Secrets

public enum SecretStoreError: Error, Sendable, Equatable {
    /// Keychain items protected "after first unlock" cannot be read before the first unlock after a reboot.
    case interactionNotAllowed
    case unexpected(Int32)
}

/// Storage for the authentication header value. Implemented with the Keychain in the app.
public protocol SecretStore: Sendable {
    func read() throws(SecretStoreError) -> String?
    func write(_ value: String) throws(SecretStoreError)
    func delete() throws(SecretStoreError)
}

public final class InMemorySecretStore: SecretStore {
    private let value: Mutex<String?>
    public init(_ value: String? = nil) { self.value = Mutex(value) }
    public func read() throws(SecretStoreError) -> String? { value.withLock { $0 } }
    public func write(_ newValue: String) throws(SecretStoreError) { value.withLock { $0 = newValue } }
    public func delete() throws(SecretStoreError) { value.withLock { $0 = nil } }
}

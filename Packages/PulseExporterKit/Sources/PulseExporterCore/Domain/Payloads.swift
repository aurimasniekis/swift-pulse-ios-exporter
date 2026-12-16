import Foundation

// Payload conventions (also documented in docs/EVENT_SCHEMA.md):
// - Units are in the property name (`M` metres, `Mps` metres/second, `Deg` degrees, `S` seconds).
// - A measurement the platform did not provide is *omitted*, never zero. When the omission needs an explanation,
//   `unavailable[field] = reason` says why (e.g. `"altitude": "invalid_vertical_accuracy"`).
// - Values attached from an earlier observation (last-known location, cached address) carry their own
//   `observedAt`/`fetchedAt` and age so they are never mistaken for event-time measurements.

public typealias UnavailableReasons = [String: String]

// MARK: - Location

public struct LocationSamplePayload: Codable, Sendable, Equatable {
    /// What produced the callback: `standard`, `significant_change`, `visit`, `one_shot`.
    public var trigger: String
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracyM: Double
    public var altitudeM: Double?
    public var ellipsoidalAltitudeM: Double?
    public var verticalAccuracyM: Double?
    public var speedMps: Double?
    public var speedAccuracyMps: Double?
    public var courseDeg: Double?
    public var courseAccuracyDeg: Double?
    public var floor: Int?
    /// From `CLLocationSourceInformation`, when the system provides it.
    public var simulatedBySoftware: Bool?
    public var producedByAccessory: Bool?
    /// A previously cached reverse-geocoding result attached with explicit provenance (never a fresh lookup).
    public var cachedAddress: AttachedAddress?
    /// Latest barometer reading at the time of the fix, when barometer logging is enabled. Has its own timestamp.
    public var barometer: AttachedBarometer?
    public var unavailable: UnavailableReasons?

    public init(
        trigger: String, latitude: Double, longitude: Double, horizontalAccuracyM: Double, altitudeM: Double? = nil,
        ellipsoidalAltitudeM: Double? = nil, verticalAccuracyM: Double? = nil, speedMps: Double? = nil,
        speedAccuracyMps: Double? = nil, courseDeg: Double? = nil, courseAccuracyDeg: Double? = nil, floor: Int? = nil,
        simulatedBySoftware: Bool? = nil, producedByAccessory: Bool? = nil, cachedAddress: AttachedAddress? = nil,
        barometer: AttachedBarometer? = nil, unavailable: UnavailableReasons? = nil
    ) {
        self.trigger = trigger
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracyM = horizontalAccuracyM
        self.altitudeM = altitudeM
        self.ellipsoidalAltitudeM = ellipsoidalAltitudeM
        self.verticalAccuracyM = verticalAccuracyM
        self.speedMps = speedMps
        self.speedAccuracyMps = speedAccuracyMps
        self.courseDeg = courseDeg
        self.courseAccuracyDeg = courseAccuracyDeg
        self.floor = floor
        self.simulatedBySoftware = simulatedBySoftware
        self.producedByAccessory = producedByAccessory
        self.cachedAddress = cachedAddress
        self.barometer = barometer
        self.unavailable = unavailable
    }
}

/// A barometer (`CMAltimeter`) reading attached to another event.
///
/// - `pressureKpa`: station pressure, not adjusted to sea level.
/// - `relativeAltitudeM`: change since barometer logging started (the reference resets whenever it restarts, for
///   example after relaunch), so it is meaningful only between samples from the same `relativeSessionStartedAt`.
/// - `absoluteAltitudeM`: barometric altitude above sea level, fused by iOS with GPS; only on supported hardware.
public struct AttachedBarometer: Codable, Sendable, Equatable {
    public var pressureKpa: Double?
    public var relativeAltitudeM: Double?
    public var relativeSessionStartedAt: Date?
    public var absoluteAltitudeM: Double?
    public var absoluteAltitudeAccuracyM: Double?
    public var absoluteAltitudePrecisionM: Double?
    public var observedAt: Date
    public var ageS: Double

    public init(
        pressureKpa: Double? = nil, relativeAltitudeM: Double? = nil, relativeSessionStartedAt: Date? = nil,
        absoluteAltitudeM: Double? = nil, absoluteAltitudeAccuracyM: Double? = nil,
        absoluteAltitudePrecisionM: Double? = nil, observedAt: Date, ageS: Double
    ) {
        self.pressureKpa = pressureKpa
        self.relativeAltitudeM = relativeAltitudeM
        self.relativeSessionStartedAt = relativeSessionStartedAt
        self.absoluteAltitudeM = absoluteAltitudeM
        self.absoluteAltitudeAccuracyM = absoluteAltitudeAccuracyM
        self.absoluteAltitudePrecisionM = absoluteAltitudePrecisionM
        self.observedAt = observedAt
        self.ageS = ageS
    }
}

public struct VisitPayload: Codable, Sendable, Equatable {
    /// `arrival` (departure unknown yet), `departure` (both known), or `visit`.
    public var kind: String
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracyM: Double
    public var arrivedAt: Date?
    public var departedAt: Date?
    public var cachedAddress: AttachedAddress?
    public var unavailable: UnavailableReasons?

    public init(
        kind: String, latitude: Double, longitude: Double, horizontalAccuracyM: Double, arrivedAt: Date?,
        departedAt: Date?, cachedAddress: AttachedAddress? = nil, unavailable: UnavailableReasons? = nil
    ) {
        self.kind = kind
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracyM = horizontalAccuracyM
        self.arrivedAt = arrivedAt
        self.departedAt = departedAt
        self.cachedAddress = cachedAddress
        self.unavailable = unavailable
    }
}

/// Address fields as returned by the geocoding provider. Every field is optional and only set when the provider
/// returned it; nothing is parsed out of free-form strings.
public struct GeocodedPlace: Codable, Sendable, Equatable {
    public var name: String?
    public var fullAddress: String?
    public var shortAddress: String?
    public var locality: String?
    public var localityWithContext: String?
    public var region: String?
    /// ISO 3166-1 region/country code as reported by the provider.
    public var regionCode: String?
    public var timeZone: String?
    /// Points of interest around the geocoded coordinate, closest first. Nil when not looked up (disabled, fix not
    /// accurate enough, or the lookup failed); empty when there are none nearby. Candidates, not a claim that the
    /// device is inside any of them.
    public var nearbyPlaces: [NearbyPlace]?

    public init(
        name: String? = nil, fullAddress: String? = nil, shortAddress: String? = nil, locality: String? = nil,
        localityWithContext: String? = nil, region: String? = nil, regionCode: String? = nil, timeZone: String? = nil,
        nearbyPlaces: [NearbyPlace]? = nil
    ) {
        self.name = name
        self.fullAddress = fullAddress
        self.shortAddress = shortAddress
        self.locality = locality
        self.localityWithContext = localityWithContext
        self.region = region
        self.regionCode = regionCode
        self.timeZone = timeZone
        self.nearbyPlaces = nearbyPlaces
    }

    /// True when there is no address (nearby places do not count).
    public var isEmpty: Bool {
        [name, fullAddress, shortAddress, locality, localityWithContext, region, regionCode, timeZone]
            .allSatisfy { $0 == nil }
    }

    /// The best single human-readable line, without inventing anything.
    public var displayLine: String? {
        shortAddress ?? fullAddress ?? name ?? localityWithContext ?? locality
    }
}

/// A named point of interest near a geocoded coordinate.
public struct NearbyPlace: Codable, Sendable, Equatable {
    public var name: String
    /// Provider category in snake_case (`cafe`, `restaurant`, `public_transport`…), when known.
    public var category: String?
    public var latitude: Double
    public var longitude: Double
    /// From the event's source coordinate, rounded to whole metres.
    public var distanceM: Double

    public init(name: String, category: String?, latitude: Double, longitude: Double, distanceM: Double) {
        self.name = name
        self.category = category
        self.latitude = latitude
        self.longitude = longitude
        self.distanceM = distanceM
    }

    public var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }

    /// The `limit` closest places to `origin`, with distances measured from it.
    public static func closest(_ places: [NearbyPlace], to origin: Coordinate, limit: Int) -> [NearbyPlace] {
        places.map { place -> NearbyPlace in
            var copy = place
            copy.distanceM = place.coordinate.distance(to: origin).rounded()
            return copy
        }
        .sorted { ($0.distanceM, $0.name) < ($1.distanceM, $1.name) }
        .prefix(max(0, limit))
        .map { $0 }
    }
}

/// A cached address attached to a later observation, with full provenance.
public struct AttachedAddress: Codable, Sendable, Equatable {
    public var source: String  // always "cache"
    public var provider: String
    public var locale: String?
    public var place: GeocodedPlace
    /// When the provider returned the result.
    public var fetchedAt: Date
    /// Coordinate that was actually geocoded.
    public var sourceLatitude: Double
    public var sourceLongitude: Double
    /// Distance between the geocoded coordinate and this event's coordinate.
    public var distanceM: Double
    /// Age of the cached result when attached.
    public var ageS: Double

    public init(
        provider: String, locale: String?, place: GeocodedPlace, fetchedAt: Date, sourceLatitude: Double,
        sourceLongitude: Double, distanceM: Double, ageS: Double
    ) {
        self.source = "cache"
        self.provider = provider
        self.locale = locale
        self.place = place
        self.fetchedAt = fetchedAt
        self.sourceLatitude = sourceLatitude
        self.sourceLongitude = sourceLongitude
        self.distanceM = distanceM
        self.ageS = ageS
    }
}

/// Enrichment published when a reverse-geocoding lookup completes for an earlier location event.
/// `occurredAt` of the enclosing event is the completion time; the measurement time is `originalOccurredAt`.
public struct GeocodedPayload: Codable, Sendable, Equatable {
    public var originalEventId: UUID
    public var originalEventType: String
    public var originalOccurredAt: Date
    public var sourceLatitude: Double
    public var sourceLongitude: Double
    public var sourceHorizontalAccuracyM: Double
    public var completedAt: Date
    public var provider: String
    public var locale: String?
    /// `miss` (fresh provider lookup) or `hit` (served from the local cache; see `cacheFetchedAt`).
    public var cacheStatus: String
    public var cacheFetchedAt: Date?
    public var cacheDistanceM: Double?
    /// Nil when the provider returned no result for the coordinate.
    public var place: GeocodedPlace?
    public var resultCount: Int
    /// Names of the user's geozones that contain the source coordinate (accounting for its accuracy).
    public var zones: [String]?

    public init(
        originalEventId: UUID, originalEventType: String, originalOccurredAt: Date, sourceLatitude: Double,
        sourceLongitude: Double, sourceHorizontalAccuracyM: Double, completedAt: Date, provider: String,
        locale: String?, cacheStatus: String, cacheFetchedAt: Date? = nil, cacheDistanceM: Double? = nil,
        place: GeocodedPlace?, resultCount: Int, zones: [String]? = nil
    ) {
        self.originalEventId = originalEventId
        self.originalEventType = originalEventType
        self.originalOccurredAt = originalOccurredAt
        self.sourceLatitude = sourceLatitude
        self.sourceLongitude = sourceLongitude
        self.sourceHorizontalAccuracyM = sourceHorizontalAccuracyM
        self.completedAt = completedAt
        self.provider = provider
        self.locale = locale
        self.cacheStatus = cacheStatus
        self.cacheFetchedAt = cacheFetchedAt
        self.cacheDistanceM = cacheDistanceM
        self.place = place
        self.resultCount = resultCount
        self.zones = zones
    }
}

extension GeocodedPayload {
    /// Same as the synthesized encoding, except the original event id is lowercase like every `event_id` on the wire
    /// (JSONEncoder writes UUIDs uppercase), so consumers can join on it directly. Decoding accepts either case.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(originalEventId.uuidString.lowercased(), forKey: .originalEventId)
        try c.encode(originalEventType, forKey: .originalEventType)
        try c.encode(originalOccurredAt, forKey: .originalOccurredAt)
        try c.encode(sourceLatitude, forKey: .sourceLatitude)
        try c.encode(sourceLongitude, forKey: .sourceLongitude)
        try c.encode(sourceHorizontalAccuracyM, forKey: .sourceHorizontalAccuracyM)
        try c.encode(completedAt, forKey: .completedAt)
        try c.encode(provider, forKey: .provider)
        try c.encodeIfPresent(locale, forKey: .locale)
        try c.encode(cacheStatus, forKey: .cacheStatus)
        try c.encodeIfPresent(cacheFetchedAt, forKey: .cacheFetchedAt)
        try c.encodeIfPresent(cacheDistanceM, forKey: .cacheDistanceM)
        try c.encodeIfPresent(place, forKey: .place)
        try c.encode(resultCount, forKey: .resultCount)
        try c.encodeIfPresent(zones, forKey: .zones)
    }
}

// MARK: - Zones

public struct ZoneTransitionPayload: Codable, Sendable, Equatable {
    public var zoneId: UUID
    public var zoneName: String
    /// `enter` or `exit`.
    public var transition: String
    public var centerLatitude: Double
    public var centerLongitude: Double
    public var radiusM: Double
    /// The previous known state (`inside`/`outside`). Transitions are never emitted from `unknown`.
    public var previousState: String
    /// `location` (the app's own location fixes) or `monitor` (iOS region monitoring, `CLMonitor`). Nil only in
    /// events queued by older builds.
    public var detectedBy: String?
    /// For `location`: the fix's distance from the zone centre and its horizontal accuracy.
    public var distanceM: Double?
    public var fixAccuracyM: Double?

    public init(
        zoneId: UUID, zoneName: String, transition: String, centerLatitude: Double, centerLongitude: Double,
        radiusM: Double, previousState: String, detectedBy: String? = nil, distanceM: Double? = nil,
        fixAccuracyM: Double? = nil
    ) {
        self.zoneId = zoneId
        self.zoneName = zoneName
        self.transition = transition
        self.centerLatitude = centerLatitude
        self.centerLongitude = centerLongitude
        self.radiusM = radiusM
        self.previousState = previousState
        self.detectedBy = detectedBy
        self.distanceM = distanceM
        self.fixAccuracyM = fixAccuracyM
    }
}

extension ZoneTransitionPayload {
    /// Same as the synthesized encoding, except the zone id is lowercase like every other id on the wire.
    /// Decoding accepts either case (events queued by older builds are uppercase).
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(zoneId.uuidString.lowercased(), forKey: .zoneId)
        try c.encode(zoneName, forKey: .zoneName)
        try c.encode(transition, forKey: .transition)
        try c.encode(centerLatitude, forKey: .centerLatitude)
        try c.encode(centerLongitude, forKey: .centerLongitude)
        try c.encode(radiusM, forKey: .radiusM)
        try c.encode(previousState, forKey: .previousState)
        try c.encodeIfPresent(detectedBy, forKey: .detectedBy)
        try c.encodeIfPresent(distanceM, forKey: .distanceM)
        try c.encodeIfPresent(fixAccuracyM, forKey: .fixAccuracyM)
    }
}

// MARK: - Motion

public struct MotionActivityPayload: Codable, Sendable, Equatable {
    /// Any of `stationary`, `walking`, `running`, `cycling`, `automotive`, `unknown`. May hold several.
    public var activities: [String]
    /// `low`, `medium`, `high`.
    public var confidence: String

    public init(activities: [String], confidence: String) {
        self.activities = activities
        self.confidence = confidence
    }
}

public struct PedometerPayload: Codable, Sendable, Equatable {
    public var intervalStart: Date
    public var intervalEnd: Date
    public var steps: Int?
    public var distanceM: Double?
    public var floorsAscended: Int?
    public var floorsDescended: Int?
    /// Totals since local midnight (`dayStart`) up to `intervalEnd`, as measured by this iPhone (Core Motion does
    /// not include Apple Watch steps; see `health.daily_summary` for merged totals).
    public var dayStart: Date?
    public var stepsToday: Int?
    public var distanceTodayM: Double?
    public var floorsAscendedToday: Int?
    public var floorsDescendedToday: Int?
    public var unavailable: UnavailableReasons?

    public init(
        intervalStart: Date, intervalEnd: Date, steps: Int?, distanceM: Double?, floorsAscended: Int?,
        floorsDescended: Int?, dayStart: Date? = nil, stepsToday: Int? = nil, distanceTodayM: Double? = nil,
        floorsAscendedToday: Int? = nil, floorsDescendedToday: Int? = nil, unavailable: UnavailableReasons? = nil
    ) {
        self.intervalStart = intervalStart
        self.intervalEnd = intervalEnd
        self.steps = steps
        self.distanceM = distanceM
        self.floorsAscended = floorsAscended
        self.floorsDescended = floorsDescended
        self.dayStart = dayStart
        self.stepsToday = stepsToday
        self.distanceTodayM = distanceTodayM
        self.floorsAscendedToday = floorsAscendedToday
        self.floorsDescendedToday = floorsDescendedToday
        self.unavailable = unavailable
    }
}

// MARK: - Health

/// The selected Health metrics for one finished local calendar day, read from HealthKit. HealthKit merges all
/// sources (iPhone, Apple Watch, other apps) the same way the Health app does. A key is present only when the day
/// had samples for it; HealthKit does not reveal whether a missing value means no data or reading not allowed.
public struct HealthDailySummaryPayload: Codable, Sendable, Equatable {
    /// Local calendar day, `yyyy-MM-dd`.
    public var date: String
    /// Time zone identifier the day was evaluated in.
    public var timeZone: String
    public var dayStart: Date
    public var dayEnd: Date
    /// Wire key (unit in the name, see `HealthDataType.keys`) → value.
    public var metrics: [String: Double]
    /// Set when the day is sent again after already being sent (for example after changing the selection);
    /// consumers should keep the newest summary per `date`.
    public var resent: Bool?
    public var source: String
    public var unavailable: UnavailableReasons?

    public init(
        date: String, timeZone: String, dayStart: Date, dayEnd: Date, metrics: [String: Double],
        resent: Bool? = nil, source: String = "healthkit", unavailable: UnavailableReasons? = nil
    ) {
        self.date = date
        self.timeZone = timeZone
        self.dayStart = dayStart
        self.dayEnd = dayEnd
        self.metrics = metrics
        self.resent = resent
        self.source = source
        self.unavailable = unavailable
    }

    public var isEmpty: Bool { metrics.isEmpty }
}

// MARK: - Device

public enum ChargeState: String, Codable, Sendable, Equatable {
    case unknown, unplugged, charging, full

    public var isExternallyPowered: Bool { self == .charging || self == .full }
}

public struct BatteryPayload: Codable, Sendable, Equatable {
    /// 0–100, omitted when the platform reports the level as unknown.
    public var levelPercent: Double?
    public var state: ChargeState
    public var unavailable: UnavailableReasons?

    public init(levelPercent: Double?, state: ChargeState, unavailable: UnavailableReasons? = nil) {
        self.levelPercent = levelPercent
        self.state = state
        self.unavailable = unavailable
    }
}

public struct PowerModePayload: Codable, Sendable, Equatable {
    public var lowPowerModeEnabled: Bool
    public init(lowPowerModeEnabled: Bool) { self.lowPowerModeEnabled = lowPowerModeEnabled }
}

public enum ThermalLevel: String, Codable, Sendable, Equatable, Comparable {
    case nominal, fair, serious, critical

    private var rank: Int {
        switch self {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        }
    }

    public static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool { lhs.rank < rhs.rank }
}

public struct ThermalPayload: Codable, Sendable, Equatable {
    public var state: ThermalLevel
    public init(state: ThermalLevel) { self.state = state }
}

/// A previously observed location attached to another event, with its own time and age.
public struct AttachedLocation: Codable, Sendable, Equatable {
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracyM: Double
    public var observedAt: Date
    public var ageS: Double

    public init(latitude: Double, longitude: Double, horizontalAccuracyM: Double, observedAt: Date, ageS: Double) {
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracyM = horizontalAccuracyM
        self.observedAt = observedAt
        self.ageS = ageS
    }
}

public struct AttachedActivity: Codable, Sendable, Equatable {
    public var activities: [String]
    public var confidence: String
    public var observedAt: Date
    public var ageS: Double

    public init(activities: [String], confidence: String, observedAt: Date, ageS: Double) {
        self.activities = activities
        self.confidence = confidence
        self.observedAt = observedAt
        self.ageS = ageS
    }
}

/// Opportunistic status snapshot. Only emitted while the app is actually executing; never back-filled.
public struct HeartbeatPayload: Codable, Sendable, Equatable {
    /// What gave the app execution time: `foreground`, `background_refresh`, `location_callback`.
    public var trigger: String
    public var batteryLevelPercent: Double?
    public var batteryState: ChargeState?
    public var lowPowerModeEnabled: Bool?
    public var thermalState: ThermalLevel?
    public var networkStatus: String?
    public var lastLocation: AttachedLocation?
    public var lastActivity: AttachedActivity?
    public var pendingEvents: Int?
    public var collectionEnabled: Bool
    public var uploadEnabled: Bool

    public init(
        trigger: String, batteryLevelPercent: Double? = nil, batteryState: ChargeState? = nil,
        lowPowerModeEnabled: Bool? = nil, thermalState: ThermalLevel? = nil, networkStatus: String? = nil,
        lastLocation: AttachedLocation? = nil, lastActivity: AttachedActivity? = nil, pendingEvents: Int? = nil,
        collectionEnabled: Bool, uploadEnabled: Bool
    ) {
        self.trigger = trigger
        self.batteryLevelPercent = batteryLevelPercent
        self.batteryState = batteryState
        self.lowPowerModeEnabled = lowPowerModeEnabled
        self.thermalState = thermalState
        self.networkStatus = networkStatus
        self.lastLocation = lastLocation
        self.lastActivity = lastActivity
        self.pendingEvents = pendingEvents
        self.collectionEnabled = collectionEnabled
        self.uploadEnabled = uploadEnabled
    }
}

// MARK: - Connectivity

public struct NetworkPathPayload: Codable, Sendable, Equatable {
    /// `satisfied`, `unsatisfied`, `requires_connection`. A connectivity *hint*: it does not prove that the
    /// configured endpoint is reachable.
    public var status: String
    /// Any of `wifi`, `cellular`, `wired`, `loopback`, `other`.
    public var interfaces: [String]
    public var isExpensive: Bool
    public var isConstrained: Bool
    public var supportsIPv4: Bool?
    public var supportsIPv6: Bool?

    public init(
        status: String, interfaces: [String], isExpensive: Bool, isConstrained: Bool, supportsIPv4: Bool? = nil,
        supportsIPv6: Bool? = nil
    ) {
        self.status = status
        self.interfaces = interfaces
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
        self.supportsIPv4 = supportsIPv4
        self.supportsIPv6 = supportsIPv6
    }

    public var isSatisfied: Bool { status == "satisfied" }

    // Explicit keys: automatic snake-casing would turn `supportsIPv4` into `supports_i_pv4`.
    enum CodingKeys: String, CodingKey {
        case status, interfaces, isExpensive, isConstrained
        case supportsIPv4 = "supportsIpv4"
        case supportsIPv6 = "supportsIpv6"
    }
}

/// The currently associated Wi-Fi network as reported by `NEHotspotNetwork.fetchCurrent`. Never a scan.
public struct WiFiPayload: Codable, Sendable, Equatable {
    public var ssid: String?
    public var bssid: String?
    public var unavailable: UnavailableReasons?

    public init(ssid: String?, bssid: String?, unavailable: UnavailableReasons? = nil) {
        self.ssid = ssid
        self.bssid = bssid
        self.unavailable = unavailable
    }
}

// MARK: - App and permissions

public struct LifecyclePayload: Codable, Sendable, Equatable {
    /// `launched`, `foreground`, `background`, `terminating`.
    public var transition: String
    public var launchedInBackground: Bool?
    /// e.g. `location` when relaunched by Core Location.
    public var launchReason: String?

    public init(transition: String, launchedInBackground: Bool? = nil, launchReason: String? = nil) {
        self.transition = transition
        self.launchedInBackground = launchedInBackground
        self.launchReason = launchReason
    }
}

public struct PermissionChangedPayload: Codable, Sendable, Equatable {
    /// `location`, `location_accuracy`, `motion`, `background_refresh`.
    public var permission: String
    public var previous: String?
    public var current: String

    public init(permission: String, previous: String?, current: String) {
        self.permission = permission
        self.previous = previous
        self.current = current
    }
}

public struct ProfileChangedPayload: Codable, Sendable, Equatable {
    public var mode: String  // the configured preset, e.g. `adaptive`
    public var from: String?
    public var to: String
    public var rule: String
    public var reason: String
    public var inputs: PolicyInputsSnapshot

    public init(mode: String, from: String?, to: String, rule: String, reason: String, inputs: PolicyInputsSnapshot) {
        self.mode = mode
        self.from = from
        self.to = to
        self.rule = rule
        self.reason = reason
        self.inputs = inputs
    }
}

public struct ConnectionTestPayload: Codable, Sendable, Equatable {
    public var note: String
    public init(note: String = "Connection test initiated by the user from the app's settings.") {
        self.note = note
    }
}

// MARK: - Payload sum type

public enum EventPayload: Sendable, Equatable {
    case locationSample(LocationSamplePayload)
    case locationVisit(VisitPayload)
    case locationGeocoded(GeocodedPayload)
    case zoneTransition(ZoneTransitionPayload)
    case motionActivity(MotionActivityPayload)
    case motionPedometer(PedometerPayload)
    case deviceBattery(BatteryPayload)
    case devicePowerMode(PowerModePayload)
    case deviceThermal(ThermalPayload)
    case deviceHeartbeat(HeartbeatPayload)
    case networkPath(NetworkPathPayload)
    case wifiCurrent(WiFiPayload)
    case appLifecycle(LifecyclePayload)
    case permissionChanged(PermissionChangedPayload)
    case trackingProfileChanged(ProfileChangedPayload)
    case connectionTest(ConnectionTestPayload)
    case healthDailySummary(HealthDailySummaryPayload)

    public var type: EventType {
        switch self {
        case .locationSample: .locationSample
        case .locationVisit: .locationVisit
        case .locationGeocoded: .locationGeocoded
        case .zoneTransition: .zoneTransition
        case .motionActivity: .motionActivity
        case .motionPedometer: .motionPedometer
        case .deviceBattery: .deviceBattery
        case .devicePowerMode: .devicePowerMode
        case .deviceThermal: .deviceThermal
        case .deviceHeartbeat: .deviceHeartbeat
        case .networkPath: .networkPath
        case .wifiCurrent: .wifiCurrent
        case .appLifecycle: .appLifecycle
        case .permissionChanged: .permissionChanged
        case .trackingProfileChanged: .trackingProfileChanged
        case .connectionTest: .connectionTest
        case .healthDailySummary: .healthDailySummary
        }
    }

    /// The associated payload as an `Encodable` value, for wire encoding of the `data` field.
    public var value: any Encodable & Sendable {
        switch self {
        case .locationSample(let v): v
        case .locationVisit(let v): v
        case .locationGeocoded(let v): v
        case .zoneTransition(let v): v
        case .motionActivity(let v): v
        case .motionPedometer(let v): v
        case .deviceBattery(let v): v
        case .devicePowerMode(let v): v
        case .deviceThermal(let v): v
        case .deviceHeartbeat(let v): v
        case .networkPath(let v): v
        case .wifiCurrent(let v): v
        case .appLifecycle(let v): v
        case .permissionChanged(let v): v
        case .trackingProfileChanged(let v): v
        case .connectionTest(let v): v
        case .healthDailySummary(let v): v
        }
    }
}

extension EventPayload: Codable {
    private enum CodingKeys: String, CodingKey { case kind, data }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(EventType.self, forKey: .kind)
        switch kind {
        case .locationSample: self = .locationSample(try c.decode(LocationSamplePayload.self, forKey: .data))
        case .locationVisit: self = .locationVisit(try c.decode(VisitPayload.self, forKey: .data))
        case .locationGeocoded: self = .locationGeocoded(try c.decode(GeocodedPayload.self, forKey: .data))
        case .zoneTransition: self = .zoneTransition(try c.decode(ZoneTransitionPayload.self, forKey: .data))
        case .motionActivity: self = .motionActivity(try c.decode(MotionActivityPayload.self, forKey: .data))
        case .motionPedometer: self = .motionPedometer(try c.decode(PedometerPayload.self, forKey: .data))
        case .deviceBattery: self = .deviceBattery(try c.decode(BatteryPayload.self, forKey: .data))
        case .devicePowerMode: self = .devicePowerMode(try c.decode(PowerModePayload.self, forKey: .data))
        case .deviceThermal: self = .deviceThermal(try c.decode(ThermalPayload.self, forKey: .data))
        case .deviceHeartbeat: self = .deviceHeartbeat(try c.decode(HeartbeatPayload.self, forKey: .data))
        case .networkPath: self = .networkPath(try c.decode(NetworkPathPayload.self, forKey: .data))
        case .wifiCurrent: self = .wifiCurrent(try c.decode(WiFiPayload.self, forKey: .data))
        case .appLifecycle: self = .appLifecycle(try c.decode(LifecyclePayload.self, forKey: .data))
        case .permissionChanged: self = .permissionChanged(try c.decode(PermissionChangedPayload.self, forKey: .data))
        case .trackingProfileChanged:
            self = .trackingProfileChanged(try c.decode(ProfileChangedPayload.self, forKey: .data))
        case .connectionTest: self = .connectionTest(try c.decode(ConnectionTestPayload.self, forKey: .data))
        case .healthDailySummary:
            self = .healthDailySummary(try c.decode(HealthDailySummaryPayload.self, forKey: .data))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .kind)
        try c.encode(value, forKey: .data)
    }
}

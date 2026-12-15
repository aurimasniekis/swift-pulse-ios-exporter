import Foundation

/// Internal event schema version. Bump when `TelemetryEvent` or a payload changes incompatibly, and teach
/// `TelemetryEvent.decodeStored` to read the older shape (queued events can outlive an app update).
public let telemetrySchemaVersion = 1

/// Every kind of event the app records. Raw values are the stable, documented `type` strings
/// (see docs/EVENT_SCHEMA.md); never rename one, add a new one instead.
public enum EventType: String, Codable, Sendable, CaseIterable {
    case locationSample = "location.sample"
    case locationVisit = "location.visit"
    case locationGeocoded = "location.geocoded"
    case zoneTransition = "zone.transition"
    case motionActivity = "motion.activity"
    case motionPedometer = "motion.pedometer"
    case deviceBattery = "device.battery"
    case devicePowerMode = "device.power_mode"
    case deviceThermal = "device.thermal"
    case deviceHeartbeat = "device.heartbeat"
    case networkPath = "network.path"
    case wifiCurrent = "wifi.current"
    case appLifecycle = "app.lifecycle"
    case permissionChanged = "permission.changed"
    case trackingProfileChanged = "tracking.profile_changed"
    case connectionTest = "diagnostics.connection_test"
    case healthDailySummary = "health.daily_summary"
}

/// Who produced the event, captured at recording time (not at send time, which may be after an app update).
public struct ProducerInfo: Codable, Sendable, Equatable {
    public enum DeviceCategory: String, Codable, Sendable { case phone, pad, mac, unknown }
    public var appVersion: String
    public var appBuild: String
    public var osName: String
    public var osVersion: String
    public var deviceCategory: DeviceCategory

    public init(appVersion: String, appBuild: String, osName: String, osVersion: String, deviceCategory: DeviceCategory) {
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.osName = osName
        self.osVersion = osVersion
        self.deviceCategory = deviceCategory
    }
}

/// Authorization and capability metadata relevant to interpreting an event.
public struct CaptureContext: Codable, Sendable, Equatable {
    /// `not_determined`, `restricted`, `denied`, `when_in_use`, `always`.
    public var locationAuthorization: String?
    /// `full` or `reduced` (approximate location).
    public var locationAccuracy: String?
    public var motionAuthorization: String?
    /// `foreground` or `background`.
    public var appState: String?
    /// Effective tracking profile when the event was recorded.
    public var trackingProfile: String?

    public init(
        locationAuthorization: String? = nil, locationAccuracy: String? = nil, motionAuthorization: String? = nil,
        appState: String? = nil, trackingProfile: String? = nil
    ) {
        self.locationAuthorization = locationAuthorization
        self.locationAccuracy = locationAccuracy
        self.motionAuthorization = motionAuthorization
        self.appState = appState
        self.trackingProfile = trackingProfile
    }
}

/// An event before it is stamped by the recorder and assigned a durable sequence by the store.
public struct EventDraft: Sendable, Equatable {
    public var id: UUID
    public var occurredAt: Date
    public var payload: EventPayload
    public var context: CaptureContext

    public init(id: UUID = UUID(), occurredAt: Date, payload: EventPayload, context: CaptureContext = CaptureContext()) {
        self.id = id
        self.occurredAt = occurredAt
        self.payload = payload
        self.context = context
    }

    public var type: EventType { payload.type }
}

/// A recorded event. Immutable once enqueued: retries send the same id, timestamps and payload.
public struct TelemetryEvent: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var schemaVersion: Int
    public var installationId: String
    public var deviceLabel: String?
    public var type: EventType
    /// When the observation happened according to its source (e.g. `CLLocation.timestamp`).
    public var occurredAt: Date
    /// When this app recorded it. Always ≥ the moment the callback arrived; may be much later than `occurredAt`
    /// for delayed or batched sensor callbacks.
    public var recordedAt: Date
    /// Durable, strictly increasing enqueue sequence; deterministic tie-breaker for equal `occurredAt`.
    public var sequence: Int64
    public var producer: ProducerInfo
    public var context: CaptureContext
    public var payload: EventPayload

    public init(
        id: UUID, schemaVersion: Int = telemetrySchemaVersion, installationId: String, deviceLabel: String?,
        type: EventType, occurredAt: Date, recordedAt: Date, sequence: Int64, producer: ProducerInfo,
        context: CaptureContext, payload: EventPayload
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.installationId = installationId
        self.deviceLabel = deviceLabel
        self.type = type
        self.occurredAt = occurredAt
        self.recordedAt = recordedAt
        self.sequence = sequence
        self.producer = producer
        self.context = context
        self.payload = payload
    }

    public func encodedForStorage() throws -> Data {
        try TelemetryJSON.storageEncoder().encode(self)
    }

    public static func decodeStored(_ data: Data) throws -> TelemetryEvent {
        try TelemetryJSON.storageDecoder().decode(TelemetryEvent.self, from: data)
    }
}

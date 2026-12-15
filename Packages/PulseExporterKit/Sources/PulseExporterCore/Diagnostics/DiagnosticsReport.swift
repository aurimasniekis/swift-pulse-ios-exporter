import Foundation

/// A redacted snapshot for troubleshooting, exported only when the user taps "Export diagnostics".
///
/// Never contains: the authentication value, coordinates, addresses, Wi-Fi names, event payloads, or the full
/// installation id. Contains: configuration shape, capability states, queue and delivery statistics, and sanitized
/// recent delivery outcomes.
public struct DiagnosticsReport: Codable, Sendable {
    public struct Endpoint: Codable, Sendable {
        public var origin: String?
        public var path: String?
        public var headerName: String
        public var credentialConfigured: Bool
        public var allowInsecureLocalHTTP: Bool
        public var validationIssues: [String]
    }

    public struct Queue: Codable, Sendable {
        public var pending: Int
        public var sendable: Int
        public var unbound: Int
        public var failed: Int
        public var bytes: Int64
        public var oldestPendingAgeS: Double?
        public var maxEvents: Int
        public var maxBytes: Int64
    }

    public struct LogLine: Codable, Sendable {
        public var at: Date
        public var eventType: String?
        public var outcome: String
        public var httpStatus: Int?
        public var message: String?
        public var latencyMs: Int
    }

    public var generatedAt: Date
    public var app: String
    public var os: String
    public var deviceCategory: String
    /// First 8 characters only.
    public var installationIdPrefix: String
    public var endpoint: Endpoint
    public var settings: [String: String]
    public var capabilities: [String: String]
    public var deliveryPhase: String
    public var lastDeliveryError: String?
    public var lastSuccessAt: Date?
    public var queue: Queue
    public var lifetimeCounters: [String: Int64]
    public var sessionCounters: [String: Int]
    public var recorderError: String?
    public var geocoding: [String: String]
    public var storeNotes: [String]
    public var recentDeliveries: [LogLine]

    public init(
        generatedAt: Date, producer: ProducerInfo, installationId: String, settings: AppSettings,
        credentialConfigured: Bool, secrets: [String], capabilities: CapabilityMatrix, delivery: DeliveryStatus,
        queue: QueueStats, counters: LifetimeCounters, recorder: RecorderStatus, geocoding: GeocodingStatus,
        storeNotes: [String], log: [DeliveryLogEntry]
    ) {
        func clean(_ s: String?) -> String? { s.map { Redactor.redact($0, secrets: secrets) } }

        self.generatedAt = generatedAt
        app = "\(producer.appVersion) (\(producer.appBuild))"
        os = "\(producer.osName) \(producer.osVersion)"
        deviceCategory = producer.deviceCategory.rawValue
        installationIdPrefix = String(installationId.prefix(8))

        let validation = ConfigurationValidator.validate(settings.endpoint)
        let url = URL(string: settings.endpoint.url.trimmingCharacters(in: .whitespaces))
        endpoint = Endpoint(
            origin: url.map(Redactor.origin(of:)),
            path: url.map { Redactor.redact($0.path, secrets: secrets) },
            headerName: settings.endpoint.headerName,
            credentialConfigured: credentialConfigured,
            allowInsecureLocalHTTP: settings.endpoint.allowInsecureLocalHTTP,
            validationIssues: validation.issues.map { "\($0.severity == .error ? "error" : "warning"): \($0.message)" })

        self.settings = [
            "collection_enabled": "\(settings.collectionEnabled)",
            "upload_paused": "\(settings.uploadPaused)",
            "preset": settings.preset.rawValue,
            "background_collection": "\(settings.backgroundCollection)",
            "motion": "\(settings.motionEnabled)",
            "pedometer": "\(settings.pedometerEnabled)",
            "battery": "\(settings.batteryEnabled)",
            "network": "\(settings.networkEnabled)",
            "wifi": "\(settings.wifiEnabled)",
            "heartbeat_interval_s": "\(Int(settings.heartbeatIntervalS))",
            "geocoding": "\(settings.geocoding.enabled)",
            "device_label_set": "\(settings.deviceLabel?.isEmpty == false)",
        ]
        self.capabilities = Dictionary(
            uniqueKeysWithValues: capabilities.states.map { ($0.key.rawValue, $0.value.code) })
        deliveryPhase = delivery.phase.label
        lastDeliveryError = clean(delivery.lastError)
        lastSuccessAt = delivery.lastSuccessAt
        self.queue = Queue(
            pending: queue.pendingCount, sendable: queue.sendableCount, unbound: queue.unboundCount,
            failed: queue.failedCount, bytes: queue.totalBytes,
            oldestPendingAgeS: queue.oldestPendingOccurredAt.map { max(0, generatedAt.timeIntervalSince($0)) },
            maxEvents: settings.storage.maxEvents, maxBytes: settings.storage.maxBytes)
        lifetimeCounters = Dictionary(uniqueKeysWithValues: counters.values.map { ($0.key.rawValue, $0.value) })
        sessionCounters = [
            "recorded": recorder.sessionRecorded, "refused": recorder.sessionRefused, "buffered": recorder.buffered,
            "lost_while_storage_unavailable": recorder.lostWhileUnavailable, "delivered": delivery.sessionDelivered,
            "retried": delivery.sessionRetried, "dead_lettered": delivery.sessionDeadLettered,
            "duplicates": delivery.sessionDuplicates,
        ]
        recorderError = recorder.lastError?.userMessage
        self.geocoding = [
            "lookups": "\(geocoding.lookups)", "failures": "\(geocoding.failures)",
            "no_results": "\(geocoding.noResults)", "cache_hits": "\(geocoding.cacheHits)",
            "last_error": clean(geocoding.lastError) ?? "",
        ]
        self.storeNotes = storeNotes
        recentDeliveries = log.prefix(50).map {
            LogLine(
                at: $0.at, eventType: $0.eventType, outcome: $0.outcome.rawValue, httpStatus: $0.httpStatus,
                message: clean($0.message), latencyMs: $0.latencyMs)
        }
    }

    public func jsonData() throws -> Data {
        let encoder = TelemetryJSON.wireEncoder()
        encoder.outputFormatting.insert(.prettyPrinted)
        return try encoder.encode(self)
    }
}

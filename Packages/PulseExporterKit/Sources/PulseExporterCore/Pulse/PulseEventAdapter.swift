import Foundation

/// One HTTP request for one event, without the credential (added by the transport at send time).
public struct PreparedRequest: Sendable, Equatable {
    public var url: URL
    public var method: String
    /// Non-secret headers only.
    public var headers: [String: String]
    public var body: Data
    public var eventId: UUID
    public var eventType: EventType
}

/// Maps internal events to the Pulse HTTP publish contract (go-pulse v0.2.2, `POST /api/v1/publish/{subject}`):
///
/// - Body: the JSON document below, stored by Pulse as the event payload.
/// - `Ce-Type: iosexporter.<type>.v1` and `Ce-Source: pulse-ios-exporter` become the CloudEvents headers.
/// - `Idempotency-Key: <event UUID>` becomes `Nats-Msg-Id`; Pulse de-duplicates retries within 2 minutes.
/// - Pulse stamps `ce-time` itself (receive time) and the HTTP API cannot override it, so the observation time
///   travels in the body as `occurred_at`.
public enum PulseEventAdapter {
    public static let ceSource = "pulse-ios-exporter"
    public static let wireSchema = "pulse-ios-exporter/event"

    public static func ceType(_ type: EventType) -> String { "iosexporter.\(type.rawValue).v1" }

    public static func idempotencyKey(_ id: UUID) -> String { id.uuidString.lowercased() }

    public static func prepare(_ event: TelemetryEvent, destination: PulseDestination) throws -> PreparedRequest {
        let body = try wireBody(event)
        return PreparedRequest(
            url: destination.url,
            method: "POST",
            headers: [
                "Content-Type": "application/json",
                "Accept": "application/json",
                "Ce-Type": ceType(event.type),
                "Ce-Source": ceSource,
                "Idempotency-Key": idempotencyKey(event.id),
            ],
            body: body,
            eventId: event.id,
            eventType: event.type)
    }

    /// Deterministic (sorted keys) JSON body. Identical bytes on every retry of the same stored event.
    public static func wireBody(_ event: TelemetryEvent) throws -> Data {
        try TelemetryJSON.wireEncoder().encode(WireEvent(event))
    }
}

/// Wire document (documented in docs/EVENT_SCHEMA.md). Field names are snake_case on the wire.
struct WireEvent: Encodable {
    struct App: Encodable { var version: String; var build: String }
    struct OS: Encodable { var name: String; var version: String }
    struct Device: Encodable { var category: String }

    var schema = PulseEventAdapter.wireSchema
    var schemaVersion: Int
    var eventId: String
    var type: String
    var occurredAt: Date
    var recordedAt: Date
    var sequence: Int64
    var installationId: String
    var deviceLabel: String?
    var app: App
    var os: OS
    var device: Device
    var context: CaptureContext
    var data: EventPayload

    init(_ e: TelemetryEvent) {
        schemaVersion = e.schemaVersion
        eventId = PulseEventAdapter.idempotencyKey(e.id)
        type = e.type.rawValue
        occurredAt = e.occurredAt
        recordedAt = e.recordedAt
        sequence = e.sequence
        installationId = e.installationId
        deviceLabel = e.deviceLabel
        app = App(version: e.producer.appVersion, build: e.producer.appBuild)
        os = OS(name: e.producer.osName, version: e.producer.osVersion)
        device = Device(category: e.producer.deviceCategory.rawValue)
        context = e.context
        data = e.payload
    }

    enum CodingKeys: String, CodingKey {
        case schema, schemaVersion, eventId, type, occurredAt, recordedAt, sequence, installationId, deviceLabel, app,
            os, device, context, data
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schema, forKey: .schema)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(eventId, forKey: .eventId)
        try c.encode(type, forKey: .type)
        try c.encode(occurredAt, forKey: .occurredAt)
        try c.encode(recordedAt, forKey: .recordedAt)
        try c.encode(sequence, forKey: .sequence)
        try c.encode(installationId, forKey: .installationId)
        try c.encodeIfPresent(deviceLabel, forKey: .deviceLabel)
        try c.encode(app, forKey: .app)
        try c.encode(os, forKey: .os)
        try c.encode(device, forKey: .device)
        try c.encode(context, forKey: .context)
        // Only the payload itself, without the internal `kind` discriminator (the type is already above).
        try c.encode(data.value, forKey: .data)
    }
}

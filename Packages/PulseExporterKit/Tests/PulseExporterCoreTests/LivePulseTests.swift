import Foundation
import Testing

@testable import PulseExporterCore

/// Opt-in integration test against a real Pulse server. Skipped unless both variables are set:
///
///     PULSE_TEST_URL='https://pulse.example.com/api/v1/publish/evt.ios-test.device.telemetry.ci' \
///     PULSE_TEST_AUTH='Bearer pulse_xxxxxxxx_…' \
///     swift test --package-path Packages/PulseExporterKit --filter LivePulse
///
/// It publishes three real events (a location sample, a battery event, a connection test) and re-sends the first one
/// with the same Idempotency-Key to observe Pulse's de-duplication. Use a token limited to a test subject.
enum LiveConfig {
    static let env = ProcessInfo.processInfo.environment
    static var isConfigured: Bool { env["PULSE_TEST_URL"] != nil && env["PULSE_TEST_AUTH"] != nil }
}

@Suite("LivePulse", .enabled(if: LiveConfig.isConfigured, "set PULSE_TEST_URL and PULSE_TEST_AUTH"))
struct LivePulse {
    static var env: [String: String] { LiveConfig.env }

    @Test func publishesEventsAndObservesIdempotency() async throws {
        let settings = EndpointSettings(url: Self.env["PULSE_TEST_URL"] ?? "", headerName: Self.env["PULSE_TEST_HEADER"] ?? "Authorization")
        let validated = ConfigurationValidator.validate(settings)
        let destination = try #require(validated.destination, "\(validated.issues.map(\.message))")
        let credential = Credential(headerName: destination.headerName, value: Self.env["PULSE_TEST_AUTH"] ?? "")
        let client = PulseHTTPClient(userAgent: "PulseExporter-LiveTest/1.0")
        let runId = UUID().uuidString.lowercased().prefix(8)
        let occurred = Date().addingTimeInterval(-90)  // an "old" observation: must survive as occurred_at

        var events = [
            makeEvent(occurredAt: occurred, type: sampleLocation()),
            makeEvent(occurredAt: occurred.addingTimeInterval(1), type: .deviceBattery(BatteryPayload(levelPercent: 64, state: .charging))),
            makeEvent(occurredAt: occurred.addingTimeInterval(2), type: .connectionTest(ConnectionTestPayload(note: "live test \(runId)"))),
        ]
        for i in events.indices {
            events[i].sequence = Int64(i + 1)
            events[i].deviceLabel = "live-test-\(runId)"
        }

        var acks: [PulseAck] = []
        for event in events {
            let result = await client.send(try PulseEventAdapter.prepare(event, destination: destination), credential: credential)
            let outcome = ResponseClassifier.classify(result)
            guard case .delivered(let ack) = outcome else {
                Issue.record("Expected delivery, got \(outcome)")
                return
            }
            let a = try #require(ack)
            #expect(a.duplicate == false)
            #expect(a.id == PulseEventAdapter.idempotencyKey(event.id), "Pulse stores Idempotency-Key as Nats-Msg-Id")
            acks.append(a)
        }

        // Retry of the first event (as after a crash before local acknowledgement).
        let retry = await client.send(try PulseEventAdapter.prepare(events[0], destination: destination), credential: credential)
        guard case .delivered(let retryAck) = ResponseClassifier.classify(retry) else {
            Issue.record("Retry not delivered: \(retry)")
            return
        }
        #expect(retryAck?.duplicate == true, "same Idempotency-Key within 2 minutes is de-duplicated")
        #expect(retryAck?.seq == acks[0].seq)

        // Printed for manual cross-checking with Pulse's explorer / MCP read tools.
        print("LIVE_PULSE run=\(runId) event_ids=\(events.map { PulseEventAdapter.idempotencyKey($0.id) }) seqs=\(acks.compactMap(\.seq)) occurred_at=\(WireTime.format(occurred))")

        let health = URL(string: "/api/v1/health", relativeTo: destination.url)!.absoluteURL
        if case .success(let r) = await client.get(health) {
            #expect(r.status == 200)
        }
    }

    @Test func wrongCredentialIsReportedAsAuthenticationBlock() async throws {
        // A single 401 is well below Pulse's ban threshold (5 in 10 minutes). Opt in separately.
        guard Self.env["PULSE_TEST_ALLOW_401"] == "1" else { return }
        let settings = EndpointSettings(url: Self.env["PULSE_TEST_URL"] ?? "")
        let destination = try #require(ConfigurationValidator.validate(settings).destination)
        let client = PulseHTTPClient(userAgent: "PulseExporter-LiveTest/1.0")
        let result = await client.send(
            try PulseEventAdapter.prepare(makeEvent(occurredAt: Date()), destination: destination),
            credential: Credential(headerName: "Authorization", value: "Bearer pulse_aaaaaaaa_invalidinvalidinvalid"))
        guard case .block(.authenticationRejected) = ResponseClassifier.classify(result) else {
            Issue.record("expected 401 block, got \(result)")
            return
        }
    }
}

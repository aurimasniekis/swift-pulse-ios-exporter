import Foundation
import Synchronization
import Testing

@testable import PulseExporterCore

/// Controllable wall clock.
final class TestClock: TimeSource {
    private let current: Mutex<Date>
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = Mutex(start) }
    func now() -> Date { current.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
    func set(_ date: Date) { current.withLock { $0 = date } }
}

/// Sleeper that returns immediately, advancing the test clock and recording the requested durations.
final class ClockSleeper: Sleeper {
    let clock: TestClock
    private let recorded = Mutex<[Duration]>([])
    init(_ clock: TestClock) { self.clock = clock }
    var durations: [Duration] { recorded.withLock { $0 } }

    func sleep(for duration: Duration) async throws {
        recorded.withLock { $0.append(duration) }
        try Task.checkCancellation()
        clock.advance(duration.inSeconds)
        await Task.yield()
    }
}

/// Polls until `condition` holds (real time), failing after `timeout`.
func eventually(
    timeout: Duration = .seconds(5), _ message: @autoclosure () -> String = "condition",
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async throws -> Bool
) async rethrows {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Timed out waiting for \(message())", sourceLocation: sourceLocation)
}

let testProducer = ProducerInfo(appVersion: "1.0", appBuild: "7", osName: "iOS", osVersion: "26.0", deviceCategory: .phone)

func makeEvent(
    id: UUID = UUID(), occurredAt: Date, type: EventPayload? = nil, recordedAt: Date? = nil
) -> TelemetryEvent {
    let payload = type ?? .deviceBattery(BatteryPayload(levelPercent: 50, state: .unplugged))
    return TelemetryEvent(
        id: id, installationId: "install-1", deviceLabel: "test phone", type: payload.type, occurredAt: occurredAt,
        recordedAt: recordedAt ?? occurredAt, sequence: 0, producer: testProducer, context: CaptureContext(),
        payload: payload)
}

func sampleLocation(lat: Double = 54.6872, lon: Double = 25.2797, accuracy: Double = 12) -> EventPayload {
    .locationSample(
        LocationSamplePayload(
            trigger: "standard", latitude: lat, longitude: lon, horizontalAccuracyM: accuracy, altitudeM: 112.5,
            verticalAccuracyM: 4, speedMps: 1.2, speedAccuracyMps: 0.5))
}

func makeStore(
    _ clock: TestClock = TestClock(), limits: StorageLimits = StorageLimits(), freeDisk: Int64? = nil
) throws -> (EventStore, PersistentStack) {
    let stack = try PersistentStack.open(location: .inMemory)
    let store = EventStore(stack: stack, limits: limits, time: clock, freeDiskSpace: { freeDisk })
    return (store, stack)
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

let testDestination = PulseDestination(
    url: URL(string: "https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.test")!, headerName: "Authorization")
let testCredential = Credential(headerName: "Authorization", value: "Bearer pulse_abcd1234_SECRETsecretSECRET")

/// Scripted transport. Records every request and the maximum observed concurrency.
final class MockTransport: PulseTransport {
    struct Sent: Sendable {
        var request: PreparedRequest
        var credential: Credential?
    }

    private let state = Mutex<(sent: [Sent], inFlight: Int, maxInFlight: Int)>(([], 0, 0))
    private let responder: @Sendable (PreparedRequest, Int) -> TransportResult
    private let latency: Duration

    init(latency: Duration = .zero, responder: @escaping @Sendable (PreparedRequest, Int) -> TransportResult) {
        self.latency = latency
        self.responder = responder
    }

    static func always(_ status: Int, headers: [String: String] = [:], body: String = "") -> MockTransport {
        MockTransport { _, _ in .success(TransportResponse(status: status, headers: headers, body: Data(body.utf8))) }
    }

    var sent: [Sent] { state.withLock { $0.sent } }
    var maxInFlight: Int { state.withLock { $0.maxInFlight } }

    func send(_ request: PreparedRequest, credential: Credential?) async -> TransportResult {
        let index = state.withLock { s -> Int in
            s.sent.append(Sent(request: request, credential: credential))
            s.inFlight += 1
            s.maxInFlight = max(s.maxInFlight, s.inFlight)
            return s.sent.count - 1
        }
        if latency > .zero {
            do { try await Task.sleep(for: latency) } catch {
                state.withLock { $0.inFlight -= 1 }
                return .failure(.cancelled)
            }
        }
        let result = responder(request, index)
        state.withLock { $0.inFlight -= 1 }
        return result
    }

    func get(_ url: URL) async -> TransportResult {
        .success(TransportResponse(status: 200, body: Data(#"{"status":"ok"}"#.utf8)))
    }
}

func created(seq: Int64 = 1, duplicate: Bool = false) -> TransportResult {
    .success(
        TransportResponse(
            status: 201, headers: ["content-type": "application/json"],
            body: Data(#"{"stream":"EVENTS","seq":\#(seq),"id":"x","duplicate":\#(duplicate)}"#.utf8)))
}

/// Network availability switch for workers.
final class NetworkSwitch: Sendable {
    private let value: Mutex<Bool>
    init(_ available: Bool = true) { value = Mutex(available) }
    var available: Bool {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

final class EndpointBox: Sendable {
    private let value: Mutex<EndpointResolution>
    init(_ resolution: EndpointResolution = .ready(ActiveEndpoint(destination: testDestination, credential: testCredential))) {
        value = Mutex(resolution)
    }
    var resolution: EndpointResolution {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

extension PreparedRequest {
    var wireJSON: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
    }
}

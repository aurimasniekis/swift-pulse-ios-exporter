import Foundation
import Synchronization
import Testing

@testable import PulseExporterCore

/// URLProtocol-backed fake server. Each test suite uses its own handler key so suites can run in parallel.
final class StubURLProtocol: URLProtocol {
    struct Captured: Sendable {
        var url: URL
        var method: String
        var headers: [String: String]
        var body: Data
    }

    typealias Handler = @Sendable (URLRequest) -> (Int, [String: String], Data)
    private static let handlers = Mutex<[String: Handler]>([:])
    private static let captured = Mutex<[String: [Captured]]>([:])

    static func install(host: String, _ handler: @escaping Handler) {
        handlers.withLock { $0[host] = handler }
        captured.withLock { $0[host] = [] }
    }

    static func requests(host: String) -> [Captured] { captured.withLock { $0[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(), let handler = Self.handlers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        let captured = Captured(
            url: url, method: request.httpMethod ?? "GET", headers: request.allHTTPHeaderFields ?? [:], body: body)
        Self.captured.withLock { $0[host, default: []].append(captured) }
        let (status, headers, data) = handler(request)
        if (300..<400).contains(status), let location = headers["Location"], let target = URL(string: location) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Pulse HTTP client")
struct PulseClientTests {
    func client() -> PulseHTTPClient {
        PulseHTTPClient(userAgent: "PulseExporter-Tests/1.0", protocolClasses: [StubURLProtocol.self])
    }

    func destination(_ host: String) -> PulseDestination {
        PulseDestination(url: URL(string: "https://\(host)/api/v1/publish/evt.ios.device.telemetry.test")!, headerName: "Authorization")
    }

    @Test func sendsPulseContractHeadersAndCredential() async throws {
        let host = "contract.test"
        StubURLProtocol.install(host: host) { _ in
            (201, ["Content-Type": "application/json"], Data(#"{"stream":"EVENTS","seq":17,"id":"abc","duplicate":false}"#.utf8))
        }
        let event = makeEvent(occurredAt: Date(), type: sampleLocation())
        let request = try PulseEventAdapter.prepare(event, destination: destination(host))
        let result = await client().send(request, credential: testCredential)
        let response = try result.get()
        #expect(response.status == 201)
        #expect(ResponseClassifier.classify(result) == .delivered(PulseAck(stream: "EVENTS", seq: 17, id: "abc", duplicate: false)))

        let captured = try #require(StubURLProtocol.requests(host: host).first)
        #expect(captured.method == "POST")
        #expect(captured.url.path == "/api/v1/publish/evt.ios.device.telemetry.test")
        #expect(captured.headers["Authorization"] == testCredential.value)
        #expect(captured.headers["Ce-Type"] == "iosexporter.location.sample.v1")
        #expect(captured.headers["Idempotency-Key"] == PulseEventAdapter.idempotencyKey(event.id))
        #expect(captured.headers["Content-Type"] == "application/json")
        #expect(captured.headers["Cookie"] == nil)
        #expect(captured.body == request.body)
    }

    @Test func doesNotFollowRedirectsSoTheCredentialCannotLeak() async throws {
        let host = "redirect.test"
        let other = "attacker.test"
        StubURLProtocol.install(host: other) { _ in (201, [:], Data()) }
        StubURLProtocol.install(host: host) { _ in (302, ["Location": "https://\(other)/steal"], Data()) }
        let event = makeEvent(occurredAt: Date())
        let result = await client().send(try PulseEventAdapter.prepare(event, destination: destination(host)), credential: testCredential)
        #expect(try result.get().status == 302)
        #expect(StubURLProtocol.requests(host: other).isEmpty, "the credential must never reach another origin")
        guard case .block(.redirect(let message)) = ResponseClassifier.classify(result) else {
            Issue.record("expected redirect block")
            return
        }
        #expect(message.contains("https://attacker.test"))
    }

    @Test func problemDetailsAreSummarizedAndRedacted() async throws {
        let host = "problem.test"
        StubURLProtocol.install(host: host) { _ in
            (403, ["Content-Type": "application/problem+json"],
             Data(#"{"title":"Forbidden","status":403,"detail":"token pulse_abcd1234_SECRETsecretSECRET has no publish grant for evt.x.y.z"}"#.utf8))
        }
        let result = await client().send(try PulseEventAdapter.prepare(makeEvent(occurredAt: Date()), destination: destination(host)), credential: testCredential)
        guard case .block(.forbidden(let message)) = ResponseClassifier.classify(result) else {
            Issue.record("expected forbidden")
            return
        }
        #expect(message.contains("no publish grant"))
        #expect(!message.contains("SECRET"))
    }

    @Test func healthCheckIsUnauthenticated() async throws {
        let host = "health.test"
        StubURLProtocol.install(host: host) { _ in (200, ["Content-Type": "application/json"], Data(#"{"status":"ok"}"#.utf8)) }
        let result = await client().get(URL(string: "https://\(host)/api/v1/health")!)
        #expect(try result.get().status == 200)
        #expect(StubURLProtocol.requests(host: host).first?.headers["Authorization"] == nil)
    }

    @Test func unreachableHostIsAConnectivityRetry() async throws {
        let result = await client().send(
            try PulseEventAdapter.prepare(makeEvent(occurredAt: Date()), destination: destination("unregistered.test")),
            credential: testCredential)
        guard case .retry(_, _, let connectivity) = ResponseClassifier.classify(result) else {
            Issue.record("expected retry, got \(result)")
            return
        }
        #expect(connectivity)
    }

    @Test func credentialDescriptionNeverRevealsTheValue() {
        #expect("\(testCredential)" == "Authorization: <redacted>")
        #expect(String(reflecting: testCredential) == "Authorization: <redacted>")
    }
}

@Suite("Configuration validation")
struct ConfigurationTests {
    func issues(_ url: String, header: String = "Authorization", insecure: Bool = false) -> [ValidationIssue] {
        ConfigurationValidator.validate(EndpointSettings(url: url, headerName: header, allowInsecureLocalHTTP: insecure)).issues
    }

    func errors(_ url: String, header: String = "Authorization", insecure: Bool = false) -> [String] {
        issues(url, header: header, insecure: insecure).filter { $0.severity == .error }.map(\.message)
    }

    @Test func acceptsAValidPulseURL() {
        let result = ConfigurationValidator.validate(EndpointSettings(url: "https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.my-phone"))
        #expect(result.destination != nil)
        #expect(result.issues.isEmpty)
    }

    @Test func requiresHTTPSByDefault() {
        #expect(!errors("http://pulse.example.com/x").isEmpty)
        #expect(!errors("ftp://pulse.example.com/x").isEmpty)
        #expect(!errors("pulse.example.com").isEmpty)
        #expect(!errors("").isEmpty)
    }

    @Test func localHTTPOnlyWhenExplicitAndLocal() {
        #expect(errors("http://192.168.1.10:8443/x", insecure: true).isEmpty)
        #expect(errors("http://localhost:8443/x", insecure: true).isEmpty)
        #expect(errors("http://pulse.local/x", insecure: true).isEmpty)
        #expect(errors("http://[::1]:8443/x", insecure: true).isEmpty)
        #expect(!errors("http://pulse.example.com/x", insecure: true).isEmpty)
        #expect(!errors("http://8.8.8.8/x", insecure: true).isEmpty)
        #expect(!errors("http://192.168.1.10/x", insecure: false).isEmpty)
        #expect(issues("http://localhost/x", insecure: true).contains { $0.severity == .warning })
    }

    @Test func rejectsCredentialsInTheURL() {
        #expect(!errors("https://user:pass@pulse.example.com/x").isEmpty)
        #expect(issues("https://pulse.example.com/x?token=abc").contains { $0.severity == .warning })
    }

    @Test func warnsAboutInvalidPulseSubjects() {
        let warnings = issues("https://p.example.com/api/v1/publish/evt.Ios.device").filter { $0.severity == .warning }
        #expect(warnings.count == 1)
        #expect(!errors("https://p.example.com/api/v1/publish/").isEmpty)
        #expect(ConfigurationValidator.pulseSubjectProblem("evt.ios.device.telemetry.my-phone") == nil)
        #expect(ConfigurationValidator.pulseSubjectProblem("evt.ios.device") != nil)
        #expect(ConfigurationValidator.pulseSubjectProblem("evt.ios.device.*") != nil)
        #expect(ConfigurationValidator.pulseSubjectProblem("foo.ios.device.x") != nil)
    }

    @Test func rejectsUnsafeHeaderNames() {
        for bad in ["Host", "Content-Type", "Cookie", "Idempotency-Key", "Ce-Type", "Proxy-Authorization", "X Bad", "X:Y", "", "Transfer-Encoding"] {
            #expect(!errors("https://p.example.com/x", header: bad).isEmpty, "\(bad)")
        }
        for good in ["Authorization", "X-Api-Key", "X-Pulse-Token"] {
            #expect(errors("https://p.example.com/x", header: good).isEmpty, "\(good)")
        }
    }

    @Test func validatesHeaderValues() {
        func severities(_ v: String, _ h: String = "Authorization") -> [ValidationIssue.Severity] {
            ConfigurationValidator.validateHeaderValue(v, headerName: h).map(\.severity)
        }
        #expect(severities("Bearer pulse_abcd1234_xyz").isEmpty)
        #expect(severities("pulse_abcd1234_xyz").contains(.error))
        #expect(severities("Bearer abc\r\nX-Injected: 1").contains(.error))
        #expect(severities("Bearer ünïcode").contains(.error))
        #expect(severities("").contains(.error))
        #expect(severities("plain-key", "X-Api-Key").isEmpty)
        #expect(severities("plain-key").contains(.warning))
    }

    @Test func fingerprintIgnoresSecretAndNormalizesCase() {
        let a = PulseDestination.fingerprint(url: URL(string: "https://Pulse.Example.com:443/api/v1/publish/evt.a.b.c")!, headerName: "Authorization")
        let b = PulseDestination.fingerprint(url: URL(string: "https://pulse.example.com/api/v1/publish/evt.a.b.c")!, headerName: "authorization")
        let c = PulseDestination.fingerprint(url: URL(string: "https://pulse.example.com/api/v1/publish/evt.a.b.d")!, headerName: "Authorization")
        let d = PulseDestination.fingerprint(url: URL(string: "https://pulse.example.com/api/v1/publish/evt.a.b.c")!, headerName: "X-Api-Key")
        #expect(a == b)
        #expect(a != c)
        #expect(a != d)
    }

    @Test func deviceLabelLimits() {
        #expect(ConfigurationValidator.validateDeviceLabel("Aurimas' iPhone").isEmpty)
        #expect(!ConfigurationValidator.validateDeviceLabel(String(repeating: "x", count: 65)).isEmpty)
        #expect(!ConfigurationValidator.validateDeviceLabel("bad\u{7}label").isEmpty)
    }
}

@Suite("Redaction")
struct RedactionTests {
    @Test func redactsTokensSchemesAndQueryParameters() {
        let input = "Authorization: Bearer pulse_abcd1234_SECRETsecretSECRET at https://u:p@h.example.com/x?token=s3cr3t&ok=1 key=abc123"
        let out = Redactor.redact(input)
        #expect(!out.contains("SECRETsecretSECRET"))
        #expect(!out.contains("s3cr3t"))
        #expect(!out.contains("u:p@"))
        #expect(!out.contains("abc123"))
        #expect(out.contains("ok=1"))
    }

    @Test func redactsConfiguredSecretsVerbatim() {
        let out = Redactor.redact("server said: my-custom-api-key-value is wrong", secrets: ["my-custom-api-key-value"])
        #expect(out == "server said: <redacted> is wrong")
        let bare = Redactor.redact("got opaque-token-12345", secrets: ["Bearer opaque-token-12345"])
        #expect(!bare.contains("opaque-token-12345"))
    }

    @Test func sanitizedURLDropsQueryAndUserInfo() {
        let url = URL(string: "https://user:pw@pulse.example.com:8443/api/v1/publish/evt.a.b.c?token=x#frag")!
        #expect(Redactor.sanitizedURL(url) == "https://pulse.example.com:8443/api/v1/publish/evt.a.b.c?<redacted>")
        #expect(Redactor.origin(of: url) == "https://pulse.example.com:8443")
    }

    @Test func diagnosticsReportContainsNoSecretsOrLocations() throws {
        var settings = AppSettings()
        settings.endpoint = EndpointSettings(url: "https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.x?api_key=leak")
        settings.deviceLabel = "Private Label"
        let secret = "Bearer pulse_abcd1234_SECRETsecretSECRET"
        var delivery = DeliveryStatus()
        delivery.lastError = "HTTP 401 for \(secret)"
        let log = [DeliveryLogEntry(at: Date(), eventId: UUID(), eventType: "location.sample", outcome: .blocked, httpStatus: 401, message: "rejected \(secret)", latencyMs: 30)]
        let report = DiagnosticsReport(
            generatedAt: Date(), producer: testProducer, installationId: "0123456789abcdef", settings: settings,
            credentialConfigured: true, secrets: [secret], capabilities: CapabilityMatrix(states: [.location: .denied]),
            delivery: delivery, queue: QueueStats(), counters: LifetimeCounters(), recorder: RecorderStatus(),
            geocoding: GeocodingStatus(), storeNotes: [], log: log)
        let json = String(decoding: try report.jsonData(), as: UTF8.self)
        #expect(!json.contains("SECRETsecretSECRET"))
        #expect(!json.contains("leak"))
        #expect(!json.contains("Private Label"))
        #expect(!json.contains("0123456789abcdef"))
        #expect(json.contains("01234567"))
        #expect(json.contains("\"location\" : \"denied\""))
    }
}

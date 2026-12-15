import Foundation

/// The authentication header. Its description never reveals the value.
public struct Credential: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var headerName: String
    public var value: String

    public init(headerName: String, value: String) {
        self.headerName = headerName
        self.value = value
    }

    public var description: String { "\(headerName): \(Redactor.placeholder)" }
    public var debugDescription: String { description }
}

public struct TransportResponse: Sendable, Equatable {
    public var status: Int
    /// Lower-cased header names.
    public var headers: [String: String]
    /// At most `PulseHTTPClient.maxResponseBytes`.
    public var body: Data
    public var latencyMs: Int
    /// For 3xx responses (never followed): where the server tried to send us.
    public var redirectLocation: String?

    public init(status: Int, headers: [String: String] = [:], body: Data = Data(), latencyMs: Int = 0, redirectLocation: String? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.latencyMs = latencyMs
        self.redirectLocation = redirectLocation
    }
}

public enum TransportFailure: Error, Sendable, Equatable {
    case timeout
    /// No route to the server (offline, DNS, connection refused/lost).
    case offline(String)
    /// TLS negotiation or certificate validation failed.
    case tls(String)
    /// Blocked by App Transport Security (e.g. http to a non-local host).
    case insecureBlocked
    case cancelled
    case other(String)

    /// Short, user-facing description (contains no request data).
    public var message: String {
        switch self {
        case .timeout: "The request timed out."
        case .offline(let m): m
        case .tls(let m): m
        case .insecureBlocked: "The system refused a plain http connection to this host."
        case .cancelled: "Cancelled."
        case .other(let m): m
        }
    }
}

public typealias TransportResult = Result<TransportResponse, TransportFailure>

public protocol PulseTransport: Sendable {
    func send(_ request: PreparedRequest, credential: Credential?) async -> TransportResult
    /// Unauthenticated GET (Pulse `GET /api/v1/health`).
    func get(_ url: URL) async -> TransportResult
}

/// URLSession transport. One request at a time is enforced by the caller (`DeliveryWorker`).
///
/// Security properties:
/// - Ephemeral session: no cookies, no cache, no credential storage.
/// - Redirects are never followed, so the credential cannot leak to another origin; a 3xx is reported as a
///   configuration problem naming the redirect origin.
/// - The credential is attached per request, never to the session configuration, and never logged.
public final class PulseHTTPClient: PulseTransport {
    public static let maxResponseBytes = 16 * 1024
    public static let requestTimeout: TimeInterval = 30
    public static let resourceTimeout: TimeInterval = 60

    private let session: URLSession
    private let userAgent: String

    public init(userAgent: String, protocolClasses: [AnyClass]? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = Self.requestTimeout
        config.timeoutIntervalForResource = Self.resourceTimeout
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 1
        if let protocolClasses { config.protocolClasses = protocolClasses }
        self.session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        self.userAgent = userAgent
    }

    deinit { session.finishTasksAndInvalidate() }

    public func send(_ request: PreparedRequest, credential: Credential?) async -> TransportResult {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let credential { urlRequest.setValue(credential.value, forHTTPHeaderField: credential.headerName) }
        return await perform(urlRequest)
    }

    public func get(_ url: URL) async -> TransportResult {
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        return await perform(urlRequest)
    }

    private func perform(_ request: URLRequest) async -> TransportResult {
        let start = ContinuousClock.now
        do {
            let (data, response) = try await session.data(for: request)
            let elapsed = ContinuousClock.now - start
            guard let http = response as? HTTPURLResponse else { return .failure(.other("Not an HTTP response")) }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let k = key as? String, let v = value as? String { headers[k.lowercased()] = v }
            }
            return .success(
                TransportResponse(
                    status: http.statusCode, headers: headers, body: data.prefix(Self.maxResponseBytes),
                    latencyMs: Int(elapsed.inSeconds * 1000),
                    redirectLocation: (300..<400).contains(http.statusCode) ? headers["location"] : nil))
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch let error as URLError {
            return .failure(Self.map(error))
        } catch {
            return .failure(.other(Redactor.redact(error.localizedDescription)))
        }
    }

    static func map(_ error: URLError) -> TransportFailure {
        switch error.code {
        case .timedOut:
            return .timeout
        case .cancelled:
            return .cancelled
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
            .internationalRoamingOff, .dataNotAllowed, .callIsActive, .resourceUnavailable:
            return .offline(error.code.description)
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
            .clientCertificateRequired:
            return .tls(error.code.description)
        case .appTransportSecurityRequiresSecureConnection:
            return .insecureBlocked
        default:
            return .other(error.code.description)
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil  // Never follow: the 3xx response is returned to the caller and reported.
    }
}

extension URLError.Code {
    fileprivate var description: String {
        switch self {
        case .notConnectedToInternet: "Not connected to the internet"
        case .networkConnectionLost: "Network connection lost"
        case .cannotConnectToHost: "Cannot connect to the server"
        case .cannotFindHost, .dnsLookupFailed: "Server name could not be resolved"
        case .internationalRoamingOff: "International roaming is off"
        case .dataNotAllowed: "Cellular data is not allowed"
        case .secureConnectionFailed: "Secure connection failed"
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot: "Server certificate is not trusted"
        case .serverCertificateHasBadDate, .serverCertificateNotYetValid: "Server certificate date is invalid"
        case .clientCertificateRejected, .clientCertificateRequired: "Client certificate problem"
        default: "URL error \(rawValue)"
        }
    }
}

// MARK: - Classification

public struct PulseAck: Codable, Sendable, Equatable {
    public var stream: String?
    public var seq: Int64?
    public var id: String?
    public var duplicate: Bool?
}

public enum BlockReason: Sendable, Equatable {
    /// 401. Pulse counts every 401 towards an automatic IP ban (5 in 10 minutes), so nothing retries automatically.
    case authenticationRejected(String)
    /// 403: missing grant for the subject, reserved subject, or the address is banned.
    case forbidden(String)
    /// 404/405/410: wrong URL.
    case endpointNotFound(String)
    case redirect(String)
    /// Systemic payload rejections or other configuration problems.
    case configuration(String)

    public var message: String {
        switch self {
        case .authenticationRejected(let m), .forbidden(let m), .endpointNotFound(let m), .redirect(let m),
            .configuration(let m):
            m
        }
    }

    public var title: String {
        switch self {
        case .authenticationRejected: "Authentication rejected"
        case .forbidden: "Not allowed"
        case .endpointNotFound: "Endpoint not found"
        case .redirect: "Endpoint redirected"
        case .configuration: "Server rejected events"
        }
    }

    public var isAuthentication: Bool {
        if case .authenticationRejected = self { return true }
        return false
    }
}

public enum DeliveryOutcome: Sendable, Equatable {
    case delivered(PulseAck?)
    /// Transient: keep the event pending and retry after backoff (at least `after` when the server said so).
    case retry(after: TimeInterval?, reason: String, connectivity: Bool)
    /// This event will never be accepted as is: move it to the failed state.
    case deadLetter(reason: String)
    /// Stop all delivery until the user fixes the configuration.
    case block(BlockReason)
    case cancelled
}

public enum ResponseClassifier {
    public static func classify(_ result: TransportResult, now: Date = Date()) -> DeliveryOutcome {
        switch result {
        case .failure(let failure):
            switch failure {
            case .cancelled: return .cancelled
            case .timeout: return .retry(after: nil, reason: "Request timed out", connectivity: true)
            case .offline(let m): return .retry(after: nil, reason: m, connectivity: true)
            case .tls(let m):
                return .retry(after: nil, reason: "\(m) (check the server certificate, or a captive Wi-Fi portal)", connectivity: false)
            case .insecureBlocked:
                return .block(.configuration("The system refused a plain http connection to this host. Use https."))
            case .other(let m): return .retry(after: nil, reason: m, connectivity: false)
            }
        case .success(let response):
            return classify(response, now: now)
        }
    }

    static func classify(_ r: TransportResponse, now: Date) -> DeliveryOutcome {
        let detail = problemSummary(r)
        switch r.status {
        case 200..<300:
            return .delivered(try? JSONDecoder().decode(PulseAck.self, from: r.body))
        case 300..<400:
            let target = r.redirectLocation.flatMap { URL(string: $0) }.map { Redactor.origin(of: $0) } ?? "another location"
            return .block(.redirect("The server redirected to \(target). Redirects are not followed so the credential cannot leak; update the URL."))
        case 401:
            return .block(.authenticationRejected(
                "HTTP 401: the credential was rejected. Delivery is paused; each rejected attempt counts towards Pulse's automatic IP ban (5 in 10 minutes). \(detail)"))
        case 403:
            return .block(.forbidden(
                "HTTP 403: not allowed — the token may lack a publish grant for this subject, the subject is reserved, or this network address is banned. \(detail)"))
        case 404, 405, 410:
            return .block(.endpointNotFound("HTTP \(r.status): check the endpoint URL. \(detail)"))
        case 408, 425, 429:
            return .retry(after: retryAfter(r.headers["retry-after"], now: now), reason: "HTTP \(r.status) \(detail)", connectivity: false)
        case 413:
            return .deadLetter(reason: "HTTP 413: the event is larger than the server accepts. \(detail)")
        case 400, 415, 422:
            return .deadLetter(reason: "HTTP \(r.status): the server rejected this event. \(detail)")
        case 500..<600:
            return .retry(after: retryAfter(r.headers["retry-after"], now: now), reason: "HTTP \(r.status) server error", connectivity: false)
        default:
            return .retry(after: retryAfter(r.headers["retry-after"], now: now), reason: "Unexpected HTTP \(r.status) \(detail)", connectivity: false)
        }
    }

    /// `Retry-After` as delta-seconds or HTTP-date (RFC 9110 §10.2.3).
    public static func retryAfter(_ value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Double(value), seconds >= 0, seconds.isFinite { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return max(0, date.timeIntervalSince(now)) }
        }
        return nil
    }

    /// Short, sanitized description of an error body (RFC 9457 problem details, or plain text).
    static func problemSummary(_ r: TransportResponse) -> String {
        struct Problem: Decodable { var title: String?; var detail: String? }
        var text: String?
        if let problem = try? JSONDecoder().decode(Problem.self, from: r.body) {
            text = [problem.title, problem.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
        } else if let contentType = r.headers["content-type"], contentType.hasPrefix("text/plain"),
            let plain = String(data: r.body.prefix(300), encoding: .utf8)
        {
            text = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if !r.body.isEmpty {
            text = "(non-JSON response body)"
        }
        guard let text, !text.isEmpty else { return "" }
        return String(Redactor.redact(text).prefix(300))
    }
}

import CryptoKit
import Foundation

/// Non-secret endpoint configuration (persisted in settings). The header *value* lives in the Keychain only.
public struct EndpointSettings: Codable, Sendable, Equatable {
    /// Full publish URL, e.g. `https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.my-phone`.
    public var url: String
    public var headerName: String
    /// Allows plain `http://` only for loopback, private-network and `.local` hosts. Off by default.
    public var allowInsecureLocalHTTP: Bool

    public init(url: String = "", headerName: String = "Authorization", allowInsecureLocalHTTP: Bool = false) {
        self.url = url
        self.headerName = headerName
        self.allowInsecureLocalHTTP = allowInsecureLocalHTTP
    }
}

/// A validated, ready-to-use destination.
public struct PulseDestination: Sendable, Equatable {
    public var url: URL
    public var headerName: String
    /// Stable identity of where data goes. Changes when the URL or header name changes, not when the secret rotates.
    public var fingerprint: String

    public init(url: URL, headerName: String) {
        self.url = url
        self.headerName = headerName
        self.fingerprint = Self.fingerprint(url: url, headerName: headerName)
    }

    public static func fingerprint(url: URL, headerName: String) -> String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false) ?? URLComponents()
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased()
        if (c.scheme == "https" && c.port == 443) || (c.scheme == "http" && c.port == 80) { c.port = nil }
        c.fragment = nil
        let normalized = (c.string ?? url.absoluteString) + "\n" + headerName.lowercased()
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Shown to the user: origin and path (no query, no secrets).
    public var displayName: String { Redactor.sanitizedURL(url) }
}

public struct ValidationIssue: Sendable, Equatable, Identifiable {
    public enum Severity: Sendable { case error, warning }
    public enum Field: Sendable { case url, headerName, headerValue, deviceLabel }

    public var severity: Severity
    public var field: Field
    public var message: String
    public var id: String { "\(field)-\(message)" }

    public init(severity: Severity, field: Field, message: String) {
        self.severity = severity
        self.field = field
        self.message = message
    }
}

public enum ConfigurationValidator {
    /// Headers the app sets itself or that must never be overridden.
    static let reservedHeaders: Set<String> = [
        "host", "content-type", "content-length", "content-encoding", "transfer-encoding", "connection", "keep-alive",
        "upgrade", "te", "trailer", "cookie", "set-cookie", "idempotency-key", "ce-type", "ce-source", "ce-time",
        "ce-id", "ce-specversion", "accept", "accept-encoding", "user-agent", "expect", "origin", "referer", "via",
        "forwarded", "x-forwarded-for", "x-forwarded-host", "x-forwarded-proto",
    ]

    /// RFC 9110 `token` characters.
    static let tokenCharacters = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

    public static func validate(_ settings: EndpointSettings) -> (destination: PulseDestination?, issues: [ValidationIssue]) {
        var issues: [ValidationIssue] = []
        let url = validateURL(settings.url, allowInsecureLocalHTTP: settings.allowInsecureLocalHTTP, issues: &issues)
        validateHeaderName(settings.headerName, issues: &issues)
        let hasErrors = issues.contains { $0.severity == .error }
        guard !hasErrors, let url else { return (nil, issues) }
        return (PulseDestination(url: url, headerName: settings.headerName.trimmingCharacters(in: .whitespaces)), issues)
    }

    static func validateURL(_ raw: String, allowInsecureLocalHTTP: Bool, issues: inout [ValidationIssue]) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        func error(_ m: String) { issues.append(ValidationIssue(severity: .error, field: .url, message: m)) }
        func warn(_ m: String) { issues.append(ValidationIssue(severity: .warning, field: .url, message: m)) }

        guard !trimmed.isEmpty else {
            error("Enter the endpoint URL.")
            return nil
        }
        guard let components = URLComponents(string: trimmed), let url = components.url,
            let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty
        else {
            error("The URL is not valid.")
            return nil
        }
        if components.user != nil || components.password != nil {
            error("Remove the user name and password from the URL; use the authentication header instead.")
        }
        if components.fragment != nil {
            error("Remove the #fragment from the URL.")
        }
        switch scheme {
        case "https":
            break
        case "http":
            if !allowInsecureLocalHTTP {
                error("Use https. Plain http is only allowed for local development when explicitly enabled.")
            } else if !isLocalDevelopmentHost(host) {
                error("Plain http is only allowed for localhost, private-network addresses and .local hosts.")
            } else {
                warn("Plain http: the credential and telemetry are sent unencrypted on your local network.")
            }
        default:
            error("Only https URLs are supported.")
        }
        if let query = components.query, !query.isEmpty {
            warn("The URL has a query string. Do not put credentials in the URL; they would appear in server logs.")
        }
        let path = components.path
        if path == "/api/v1/publish" || path == "/api/v1/publish/" {
            error("Add the subject to the URL: /api/v1/publish/evt.<domain>.<entity>.<action>[.<key>].")
        } else if path.hasPrefix("/api/v1/publish/") {
            let subject = String(path.dropFirst("/api/v1/publish/".count))
            if let problem = pulseSubjectProblem(subject) {
                warn("This looks like a Pulse publish URL, but the subject \(problem) Pulse will answer 422.")
            }
        }
        return url
    }

    static func validateHeaderName(_ raw: String, issues: inout [ValidationIssue]) {
        let name = raw.trimmingCharacters(in: .whitespaces)
        func error(_ m: String) { issues.append(ValidationIssue(severity: .error, field: .headerName, message: m)) }
        if name.isEmpty {
            error("Enter the authentication header name (Pulse uses Authorization).")
            return
        }
        if name.count > 64 || name.unicodeScalars.contains(where: { !tokenCharacters.contains($0) }) {
            error("Header names may only contain letters, digits and !#$%&'*+-.^_`|~.")
            return
        }
        let lower = name.lowercased()
        if reservedHeaders.contains(lower) || lower.hasPrefix("proxy-") || lower.hasPrefix("sec-")
            || lower.hasPrefix("ce-") || lower.hasPrefix("content-")
        {
            error("\(name) is set by the app or the system and cannot carry the credential.")
        }
    }

    /// Validates the secret header value without echoing it.
    public static func validateHeaderValue(_ value: String, headerName: String) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func add(_ s: ValidationIssue.Severity, _ m: String) {
            issues.append(ValidationIssue(severity: s, field: .headerValue, message: m))
        }
        if value.isEmpty {
            add(.error, "Enter the authentication value.")
            return issues
        }
        if value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) {
            add(.error, "The value contains line breaks or control characters.")
        }
        if value.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\t" || $0.value == 0x7F || $0.value > 0x7E }) {
            add(.error, "The value must be printable ASCII.")
        }
        if value.count > 4096 { add(.error, "The value is too long.") }
        if value != value.trimmingCharacters(in: .whitespaces) {
            add(.warning, "The value starts or ends with spaces.")
        }
        if headerName.caseInsensitiveCompare("Authorization") == .orderedSame {
            if value.hasPrefix("pulse_") {
                add(.error, "Pulse expects \"Bearer pulse_…\". Add the \"Bearer \" prefix.")
            } else if !value.lowercased().hasPrefix("bearer ") && !value.lowercased().hasPrefix("basic ") {
                add(.warning, "Authorization values usually start with a scheme such as \"Bearer \".")
            }
        }
        return issues
    }

    public static func validateDeviceLabel(_ label: String) -> [ValidationIssue] {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 64 {
            return [ValidationIssue(severity: .error, field: .deviceLabel, message: "Use at most 64 characters.")]
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return [ValidationIssue(severity: .error, field: .deviceLabel, message: "Remove control characters.")]
        }
        return []
    }

    /// Mirrors go-pulse `envelope.ValidateSubject` (checked against v0.2.2).
    static func pulseSubjectProblem(_ subject: String) -> String? {
        let decoded = subject.removingPercentEncoding ?? subject
        if decoded.utf8.count > 256 { return "is longer than 256 bytes." }
        if !decoded.hasPrefix("evt.") { return "must start with evt." }
        let tokens = decoded.split(separator: ".", omittingEmptySubsequences: false)
        if tokens.count < 4 { return "needs at least evt.<domain>.<entity>.<action>." }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_-")
        for token in tokens where token.isEmpty || token.unicodeScalars.contains(where: { !allowed.contains($0) }) {
            return "token \"\(token)\" must match [a-z0-9_-]+."
        }
        return nil
    }

    /// Loopback, RFC 1918/6598 private IPv4, IPv6 ULA/link-local, `.local` mDNS names and `localhost`.
    public static func isLocalDevelopmentHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") { return true }
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        if parts.count == 4 && host.split(separator: ".").count == 4 {
            switch (parts[0], parts[1]) {
            case (127, _), (10, _), (192, 168): return true
            case (172, 16...31): return true
            case (100, 64...127): return true
            case (169, 254): return true
            default: return false
            }
        }
        if host.contains(":") {
            return host == "::1" || host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80")
        }
        return false
    }
}

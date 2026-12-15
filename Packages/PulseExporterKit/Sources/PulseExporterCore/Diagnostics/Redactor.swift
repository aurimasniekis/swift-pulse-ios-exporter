import Foundation

/// Removes credentials and other secrets from text before it is logged, displayed or exported.
///
/// Applied to every server message, error description and diagnostic export. It is defence in depth: secrets are
/// never put into those strings on purpose, but server error bodies or URLs could echo them back.
public enum Redactor {
    public static let placeholder = "<redacted>"

    /// - Parameter secrets: exact values to remove as well (e.g. the configured header value).
    public static func redact(_ text: String, secrets: [String] = []) -> String {
        var result = text
        for secret in secrets where secret.count >= 4 {
            result = result.replacingOccurrences(of: secret, with: placeholder)
            // Also the bare token when the configured value is "Bearer <token>".
            if let token = secret.split(separator: " ", maxSplits: 1).last, token.count >= 8, String(token) != secret {
                result = result.replacingOccurrences(of: String(token), with: placeholder)
            }
        }
        for (pattern, template) in patterns {
            result = pattern.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: template)
        }
        return result
    }

    /// `scheme://host[:port]` only — paths can carry routing tokens, query strings can carry secrets.
    public static func origin(of url: URL) -> String {
        var c = URLComponents()
        c.scheme = url.scheme
        c.host = url.host()
        c.port = url.port
        return c.string ?? "<invalid url>"
    }

    /// The URL without user info, query or fragment.
    public static func sanitizedURL(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "<invalid url>" }
        c.user = nil
        c.password = nil
        if c.query != nil { c.query = placeholder }
        c.fragment = nil
        return c.string?.replacingOccurrences(of: "%3Credacted%3E", with: placeholder) ?? "<invalid url>"
    }

    private static let patterns: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            // Pulse tokens: pulse_<prefix>_<secret>, and personal access tokens.
            (#"pulse_(pat_)?[A-Za-z0-9]{4,}_[A-Za-z0-9_\-]{8,}"#, "pulse_" + placeholder),
            // Authorization schemes.
            (#"(?i)\b(bearer|basic|token|apikey|api-key)\s+[A-Za-z0-9._~+/\-=]{8,}"#, "$1 " + placeholder),
            // key=value style secrets in URLs or messages.
            (#"(?i)\b(token|access_token|api_key|apikey|key|secret|password|auth|signature)=([^&\s"]+)"#, "$1=" + placeholder),
            // URL user info.
            (#"(?i)(https?://)[^/@\s:]+(:[^/@\s]*)?@"#, "$1" + placeholder + "@"),
        ]
        return specs.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
        }
    }()
}

# Security

## Reporting

Please report vulnerabilities privately via GitHub Security Advisories on this repository rather than public issues.

## Measures

- **Credential handling**: header value stored only in the Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`);
  set per request, never in `URLSessionConfiguration`, logs, settings, diagnostics or the UI after saving.
- **Transport**: HTTPS required. Plain http only when the user enables "local development" *and* the host is loopback,
  RFC 1918, link-local, ULA or `.local`. ATS allows only local networking.
- **No redirects**: `URLSession` redirects are refused, so a credential cannot be forwarded cross-origin; the user sees the
  redirect target's origin.
- **Ephemeral session**: no cookies, URL cache or credential storage.
- **Header validation**: header names must be RFC 7230 tokens and must not be one of the headers the app controls
  (`Host`, `Content-*`, `Ce-*`, `Idempotency-Key`, `Cookie`, `Transfer-Encoding`, `Proxy-*`, `Sec-*`, …). Values reject CR,
  LF, NUL and non-ASCII (header injection).
- **URL validation**: user-info (`user:pass@`) and fragments rejected; query strings warned about.
- **Redaction**: `Redactor` strips the configured secret, `pulse_…` tokens, Bearer/Basic credentials, secret-looking
  query parameters and URL user-info from every stored or displayed message; problem details are length-capped.
- **Ban safety**: a 401 is never retried automatically (Pulse bans an IP after 5 failures in 10 minutes).
- **Data at rest**: file protection plus backup exclusion for the queue.
- **Dependencies**: none beyond Apple frameworks.

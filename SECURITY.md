# Security policy

## Supported versions

Only the latest release and the `main` branch receive fixes.

## Reporting a vulnerability

Please **do not** open a public issue. Report it privately through
[GitHub's private vulnerability reporting](https://github.com/aurimasniekis/swift-pulse-ios-exporter/security/advisories/new)
with steps to reproduce, the affected version and the impact you see. This is a personal project maintained in spare
time, so please allow some time for a reply. Once a fix is released, the advisory is published with credit, unless you
prefer otherwise.

Things that are in scope include leaking the endpoint credential (to logs, the UI, diagnostics, other origins or
backups), sending data anywhere other than the configured endpoint, bypassing the HTTPS requirement, header
injection, and reading the on-device queue without the device being unlocked first. Problems in the Pulse server
itself belong to [go-pulse](https://github.com/aurimasniekis/go-pulse).

## How the app protects data

- **Credential**: the header value is stored only in the Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`,
  not synced, not backed up). It is attached per request and never kept in the `URLSessionConfiguration`, logs,
  settings, diagnostics or the UI after saving.
- **Transport**: HTTPS is required. Plain http is allowed only when the user turns on "local development" *and* the
  host is loopback, RFC 1918, link-local, ULA or `.local`; App Transport Security allows local networking only.
- **No redirects**: redirects are refused, so a credential can never be forwarded to another origin. The user sees the
  redirect target's origin instead.
- **Ephemeral session**: no cookies, URL cache or credential storage.
- **Header validation**: header names must be RFC 7230 tokens and may not be headers the app controls (`Host`,
  `Content-*`, `Ce-*`, `Idempotency-Key`, `Cookie`, `Transfer-Encoding`, `Proxy-*`, `Sec-*`, …). Values reject CR,
  LF, NUL and non-ASCII characters.
- **URL validation**: user info (`user:pass@`) and fragments are rejected; query strings are warned about.
- **Redaction**: `Redactor` strips the configured secret, `pulse_…` tokens, Bearer and Basic credentials,
  secret-looking query parameters and URL user info from every stored or displayed message. Server problem details
  are length-capped.
- **Ban safety**: a `401` is never retried automatically, because Pulse bans an IP after 5 failures in 10 minutes.
- **Data at rest**: the queue database uses file protection (`completeUntilFirstUserAuthentication`) and is excluded
  from backups.
- **Dependencies**: none besides Apple frameworks.

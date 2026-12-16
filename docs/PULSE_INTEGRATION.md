# Pulse integration

This contract was checked against the go-pulse source at commit `2e7075684a7f` (v0.2.2) in the following files:

- `docs/API.md`
- `docs/ENVELOPE.md`
- `internal/api/ingest.go`
- `internal/api/public.go`
- `pkg/pulse/envelope/envelope.go`
- `internal/ban/ban.go`
- `internal/tokens/tokens.go`

A live server also reported version 0.2.2. Anything this document does not mark as verified is an assumption.

## Request

The app sends exactly **one event per request** to the configured URL:

```
POST {configured URL}                    e.g. https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.my-phone
{Header name}: {secret value}            default: Authorization: Bearer pulse_<prefix>_<secret>
Content-Type: application/json
Accept: application/json
Ce-Type: iosexporter.<event type>.v1    e.g. iosexporter.location.sample.v1
Ce-Source: pulse-ios-exporter
Idempotency-Key: <event UUID, lowercase>
User-Agent: PulseExporter/<version> (iOS <version>)

<JSON body, see EVENT_SCHEMA.md>
```

- **Subject.** The subject is the last path segment and is chosen by whoever configures the URL. Pulse requires
  `evt.<domain>.<entity>.<action>[.<key>…]`: at least 4 tokens of `[a-z0-9_-]`, at most 256 bytes. When a URL looks
  like a Pulse publish URL, the app checks this and warns. It does not refuse the URL, because other servers may use
  other rules.
- **Event time.** Pulse's HTTP ingest stamps `ce-time` with the time it *receives* the request, and a client cannot
  override it. The time the observation actually happened is therefore carried in the body as `occurred_at`.
  Consumers should use `occurred_at` and not the envelope time, especially for events delivered from an offline
  backlog.
- **`Idempotency-Key`.** Pulse stores this as `Nats-Msg-Id`. JetStream deduplicates within the stream's duplicate
  window, which defaults to **2 minutes** in Pulse. Retries reuse the same key and the same body bytes.
- **Credentials and redirects.** The credential is attached to each request individually. It is never stored in the
  `URLSession` configuration, cookies or the URL cache. Redirects are never followed (see below).

## Response handling

| Response | Pulse meaning | App behavior |
|---|---|---|
| `201` `{stream, seq, id, duplicate}` | Stored (or duplicate) | Event removed from queue; `duplicate:true` counted |
| other `2xx` | — | Delivered |
| `3xx` | — | **Not followed**; delivery blocked, origin of the target shown |
| `400`, `415`, `422` | Bad request / invalid subject | Event moved to *failed*; after 3 in a row, delivery **blocked** as a configuration problem |
| `401` | Missing/invalid token | Delivery **blocked immediately**, no retry; manual resume is refused for 30 s unless the credential changed |
| `403` | No grant, reserved subject, **or IP banned** | Delivery **blocked**; the problem `detail` is shown (redacted) |
| `404`, `405`, `410` | Wrong URL | Delivery **blocked** |
| `408`, `425`, `429`, `5xx` | Transient / rate limited | Retry with backoff; `Retry-After` honored (seconds or HTTP date, max 1 h) |
| `413` | Body over ~1 MiB | Event moved to *failed*, queue continues |
| timeout, offline, DNS, connection lost | — | Retry; waits for a network path change when offline |
| TLS failure | — | Retry with backoff (may be a captive portal) |
| ATS refusal (http to non-local host) | — | Delivery **blocked** |

**Why 401 is never retried automatically.** Pulse counts every 401 per IP, and **5 failures within 10 minutes ban the
IP**. A banned IP gets 403 on every route until the ban expires or an operator lifts it. Automatic retries with a bad
token would lock the whole network out. For the same reason, the connection test's "Publish" button pauses for 2
minutes after an authentication failure.

Problem details (RFC 9457 `application/problem+json`) are reduced to `title: detail`, capped at 300 characters, and
passed through the redactor before they are stored or shown. Pulse's 429 body is plain text (`rate limited`) with
`Retry-After: 1`.

**Rate limits.** Pulse allows 20 requests/s per IP (burst 40). The exporter sends one request at a time, so it stays
well below this even while draining a backlog.

## Delivery guarantees

- **At least once.** An event is deleted locally only after a `2xx`. If the app is killed after Pulse stored the event
  but before the local delete, the event is sent again on the next attempt. Within 2 minutes Pulse reports
  `duplicate: true`. After that it stores a second copy. **Consumers should deduplicate on `event_id`** (also available
  as the message id).
- **Order.** Events are sent oldest first by `(occurred_at, sequence)`, with one request in flight. Order is preserved
  among events in the queue. An event recorded late with an earlier `occurred_at` cannot reorder events that were
  already delivered. Visits, for example, are reported by iOS after departure. Consumers that need strict time order
  should sort by `occurred_at`.
- **No silent loss.**
  - When storage limits are reached, *new* events are refused and counted.
  - Queued events are never evicted automatically.
  - Events rejected by the server stay in the visible *failed* list until the user retries or deletes them.
- **Endpoint changes.**
  - Each event is bound to a destination fingerprint when it is recorded. The fingerprint is SHA-256 of the URL plus
    the header name; it does not include the secret.
  - Changing the URL or header name leaves existing events unsent. The app shows how many are waiting and offers
    **Send to current endpoint** or **Delete**.
  - Rotating only the secret keeps the destination.

## Live verification

`LivePulseTests` (opt-in via `PULSE_TEST_URL` and `PULSE_TEST_AUTH`) publishes a location event, a battery event and a
connection-test event, then re-sends the first one to observe `duplicate: true`. It prints the event ids so they can
be found in Pulse.

*Status:* the app itself has delivered events to a Pulse v0.2.2 server from an iPhone (location, motion, pedometer,
battery, network, geocoding, zone and Health events, including events recorded while the app ran in the background). The
opt-in `LivePulseTests` suite, which checks `duplicate: true` explicitly, needs a token in the environment and is not
run in CI.

## Unverified or open points

- Reverse proxies in front of Pulse (Cloudflare, nginx) can return HTML error pages or challenge pages. These are
  classified by status code only.
- Whether a deployment changed the JetStream duplicate window from the 2-minute default.
- The batch endpoint (`/api/v1/publish/{subject}/batch`) exists but is intentionally unused. The requirement is one
  event per request.

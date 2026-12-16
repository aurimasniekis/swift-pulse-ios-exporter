# Pulse Exporter for iOS

An iPhone and iPad app that records device telemetry using public Apple APIs, queues it durably on the device, and
delivers it **one event per HTTP request, oldest first** to a [Pulse](https://github.com/aurimasniekis/go-pulse)
server (`POST /api/v1/publish/{subject}`, backed by NATS JetStream).

- **Telemetry**: location samples, visits, significant-change wakes, geozone entry/exit (`CLMonitor`), motion activity,
  step summaries, battery, Low Power Mode, thermal state, network path, app lifecycle, permission changes, optional
  current Wi-Fi network, optional reverse-geocoded addresses and nearby place names, an optional daily Apple Health summary, and
  opportunistic heartbeats.
- **Durable offline queue**: Core Data (SQLite) with file protection. Events survive relaunches, are never evicted
  silently, and are delivered at least once.
- **Honest delivery**: a single request in flight, exponential backoff with jitter, and `Retry-After` support. A 401
  stops delivery immediately: Pulse bans an IP after 5 failures. Rejected events go to a visible "failed" list.
- **Adaptive tracking**: switches between low-power, balanced, driving and high-accuracy profiles using charging state,
  driving detection, battery, Low Power Mode and thermal state. Every change is recorded with the inputs that caused it.
- **Privacy**: nothing is collected until you enable it. Data goes nowhere except the endpoint you configure. There are
  no third-party SDKs and no analytics. The credential is kept in the Keychain.

## Requirements

- iOS / iPadOS **26.0** or later.
- Xcode **26.3** or later with the iOS 26.2 platform installed (Xcode → Settings → Components).
- A Pulse server (v0.2.x) and a token with a publish grant for your subject.

## Getting started

```sh
git clone https://github.com/aurimasniekis/swift-pulse-ios-exporter.git
cd swift-pulse-ios-exporter
open PulseExporter.xcodeproj
```

### Building and signing

The project has no team ID or personal bundle identifier committed. To run on a device, create
`Config/Signing.local.xcconfig`. It is git-ignored.

```
DEVELOPMENT_TEAM = ABCDE12345
PULSE_BUNDLE_ID = com.example.pulse-exporter
```

A free Apple ID ("Personal Team") is enough for everything except the optional Wi-Fi information. To enable Wi-Fi
information (paid team only):

1. Add `PULSE_APP_ENTITLEMENTS = Config/PulseExporter-WiFi.entitlements` to your local xcconfig.
2. Set `PEWiFiInfoEntitled` to `true` in `Config/PulseExporter-Info.plist`.

The background task identifiers are derived from the bundle identifier, so they follow any change automatically.

### Configure the endpoint

In the app, open **Settings → Pulse endpoint** and fill in:

| Field | Example |
|---|---|
| Publish URL | `https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.my-phone` |
| Header name | `Authorization` |
| Value | `Bearer pulse_xxxxxxxx_…` (stored only in the Keychain) |

The URL is the complete publish URL, subject included. The app does not build subjects itself. Use one subject per
device, or anything your Pulse grants allow. See [docs/PULSE_INTEGRATION.md](docs/PULSE_INTEGRATION.md).

To test the endpoint, use **Check server**. It calls the unauthenticated `/api/v1/health` and sends no event.
**Publish test event…** sends one real event, after you confirm.

## Tests

```sh
# Core logic: queue, delivery, policies, encoding, geocoding, zones. Runs on macOS, no simulator needed.
swift test --package-path Packages/PulseExporterKit

# App, hosted tests and UI smoke tests
xcodebuild -project PulseExporter.xcodeproj -scheme PulseExporter \
  -destination 'platform=iOS Simulator,name=iPhone 17' test CODE_SIGNING_ALLOWED=NO

# Optional live test against a real Pulse server. Publishes 3 events and retries 1.
PULSE_TEST_URL='https://pulse.example.com/api/v1/publish/evt.ios-test.device.telemetry.ci' \
PULSE_TEST_AUTH='Bearer pulse_…' \
swift test --package-path Packages/PulseExporterKit --filter LivePulse
```

UI tests launch the app with `-ui-testing`. That uses an in-memory database, settings and credential store, plus a
transport that accepts every event without touching the network.

## Documentation

| Document | Contents |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Components, data flow, concurrency |
| [docs/EVENT_SCHEMA.md](docs/EVENT_SCHEMA.md) | Wire format, every event type, examples |
| [docs/PULSE_INTEGRATION.md](docs/PULSE_INTEGRATION.md) | Pulse contract, response handling, delivery guarantees |
| [docs/BACKGROUND_AND_CAPABILITIES.md](docs/BACKGROUND_AND_CAPABILITIES.md) | What iOS allows in the background, and the limits |
| [docs/GEOCODING.md](docs/GEOCODING.md) | Reverse geocoding design, cache and provenance |
| [docs/DECISIONS.md](docs/DECISIONS.md) | Design decisions and alternatives considered |
| [docs/DEVICE_TEST_PLAN.md](docs/DEVICE_TEST_PLAN.md) | Scenarios that need a physical device |
| [PRIVACY.md](PRIVACY.md), [SECURITY.md](SECURITY.md), [CONTRIBUTING.md](CONTRIBUTING.md) | |

## Limitations

The Simulator cannot show real background behavior. iOS decides when a suspended app is woken. A force-quit app is
not relaunched by significant-change or visit events. Background app refresh is opportunistic. See
[docs/BACKGROUND_AND_CAPABILITIES.md](docs/BACKGROUND_AND_CAPABILITIES.md) for the details.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

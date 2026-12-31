<p align="center">
  <img src="docs/images/icon.png" width="96" height="96" alt="Pulse Exporter icon">
</p>

<h1 align="center">Pulse Exporter for iOS</h1>

<p align="center">
  Your iPhone's location, motion, health and device telemetry, delivered to <strong>your own</strong>
  <a href="https://github.com/aurimasniekis/go-pulse">Pulse</a> event bus.
</p>

<p align="center">
  <a href="https://aurimasniekis.github.io/swift-pulse-ios-exporter/"><strong>Website</strong></a> ·
  <a href="https://aurimasniekis.github.io/swift-pulse-ios-exporter/getting-started">Get started</a> ·
  <a href="https://aurimasniekis.github.io/swift-pulse-ios-exporter/docs/event-schema">Event schema</a> ·
  <a href="https://aurimasniekis.github.io/swift-pulse-ios-exporter/support">Support</a>
</p>

<p align="center">
  <a href="https://github.com/aurimasniekis/swift-pulse-ios-exporter/actions/workflows/ci.yml"><img src="https://github.com/aurimasniekis/swift-pulse-ios-exporter/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <img src="https://img.shields.io/badge/iOS%20%7C%20iPadOS-26.0%2B-blue" alt="iOS and iPadOS 26.0+">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-green" alt="Apache 2.0 license"></a>
</p>

<p align="center">
  <img src="docs/images/dashboard.png" width="160" alt="Dashboard">
  <img src="docs/images/map.png" width="160" alt="Map with the recorded trail">
  <img src="docs/images/zone-editor.png" width="160" alt="Placing a geozone on the map">
  <img src="docs/images/events.png" width="160" alt="Event counters and delivery history">
  <img src="docs/images/event-detail.png" width="160" alt="An event's exact JSON body">
</p>

Pulse Exporter is an iPhone and iPad app that records device telemetry with public Apple APIs, keeps it in a durable
queue on the device, and sends it **one event per HTTP request, oldest first** to a Pulse server
(`POST /api/v1/publish/{subject}`, backed by NATS JetStream). There is no cloud service in between: events go only to
the endpoint you configure.

> [!NOTE]
> The app is not on the App Store. You build it from source with Xcode and install it on your own device; a free Apple
> ID is enough.

## Features

**Collection** (each source is off until you turn it on)

- **Location**: fixes with accuracy, altitude, speed and course; visits; significant-change wakes; an optional
  barometer reading (pressure and relative altitude) on each fix.
- **Geozones**: up to 20 circular zones, placed anywhere by tapping the map, searching for a place or pasting
  coordinates. Entry and exit are detected from the app's own location fixes and from iOS region monitoring
  (`CLMonitor`), whichever sees the crossing first.
- **Motion**: activity changes (walking, running, cycling, automotive…) and step, distance and floor summaries,
  including today's totals.
- **Apple Health**: an optional daily summary of any HealthKit data you choose (about 190 types: activity, heart,
  sleep, vitals, nutrition, symptoms, workouts, State of Mind…). See [docs/HEALTH_DATA.md](docs/HEALTH_DATA.md).
- **Device**: battery level and charging, Low Power Mode, thermal state, network path, app lifecycle, permission
  changes and opportunistic heartbeats. Optionally the current Wi-Fi network (needs a paid developer account).

**Enrichment**

- **Reverse geocoding** with Apple Maps: the address of a fix, plus up to 10 **nearby places** (cafés, stops, parks…)
  sorted by distance. Sent as separate `location.geocoded` events, so location events are never delayed or changed.

**Delivery**

- **Durable offline queue** in Core Data with file protection. Events survive relaunches and reboots and are never
  evicted silently.
- **At-least-once delivery** with a stable `Idempotency-Key`, one request in flight, exponential backoff with jitter,
  and `Retry-After` support.
- **Safe failure handling**: a `401` stops delivery at once (Pulse bans an IP after 5 failures), redirects are never
  followed, and rejected events go to a visible *failed* list instead of disappearing.
- **Event inspector**: every recorded event can be opened to see its exact JSON body, headers and delivery attempts.

**Battery-aware tracking**

- An **adaptive mode** switches between low-power, balanced, driving and high-accuracy profiles from charging state,
  driving detection, battery level, Low Power Mode and thermal state. Every switch is recorded with the reason. Fixed
  presets are available too.

**Privacy**

- No third-party SDKs, analytics or crash reporters. The credential is kept in the Keychain. See
  [PRIVACY.md](PRIVACY.md).

## What an event looks like

```json
{
  "schema": "pulse-ios-exporter/event",
  "schema_version": 1,
  "event_id": "6f9619ff-8b86-d011-b42d-00cf4fc964ff",
  "type": "location.sample",
  "occurred_at": "2026-12-15T17:45:01.004809Z",
  "recorded_at": "2026-12-15T17:45:03.504809Z",
  "sequence": 42,
  "installation_id": "…",
  "app": { "build": "7", "version": "1.0" },
  "os": { "name": "iOS", "version": "26.0" },
  "device": { "category": "phone" },
  "context": { "app_state": "background", "location_accuracy": "full", "location_authorization": "always" },
  "data": {
    "latitude": 54.6872, "longitude": 25.2797, "horizontal_accuracy_m": 12,
    "altitude_m": 112.5, "vertical_accuracy_m": 4, "speed_mps": 1.2, "trigger": "standard"
  }
}
```

Units are part of field names (`_m`, `_mps`, `_s`), missing measurements are omitted rather than sent as `0`, and
`occurred_at` is when the observation happened, even for events delivered hours later from the offline queue. Every
event type is documented in [docs/EVENT_SCHEMA.md](docs/EVENT_SCHEMA.md).

## Requirements

- iPhone or iPad with iOS / iPadOS **26.0** or later.
- A Mac with **Xcode 26.3** or later and the iOS 26.2 platform (Xcode → Settings → Components).
- A [Pulse](https://github.com/aurimasniekis/go-pulse) server (v0.2.x) and a token that may publish to your subject.

## Getting started

### 1. Build and install

```sh
git clone https://github.com/aurimasniekis/swift-pulse-ios-exporter.git
cd swift-pulse-ios-exporter
```

No team ID or personal bundle identifier is committed. Create `Config/Signing.local.xcconfig` (it is git-ignored):

```
DEVELOPMENT_TEAM = ABCDE12345
PULSE_BUNDLE_ID = com.example.pulse-exporter
```

Your team ID is in Xcode → Settings → Accounts. Then open `PulseExporter.xcodeproj`, pick your device and run. With a
free Apple ID ("Personal Team"), the app must be re-installed every 7 days.

<details>
<summary>Optional: TestFlight (paid developer account only)</summary>

TestFlight installs and updates the app over the internet, without a cable or the Mac nearby. Each build lasts 90 days.

1. In [App Store Connect](https://appstoreconnect.apple.com), create an app with your bundle identifier.
2. Run `scripts/testflight.sh`. It archives a Release build and uploads it, numbering builds by commit count.
3. When the build has been processed, add yourself as an internal tester under TestFlight and install the app from
   the TestFlight app on your iPhone.

</details>

<details>
<summary>Optional: current Wi-Fi network (paid developer account only)</summary>

Add `PULSE_WIFI_INFO = YES` to `Config/Signing.local.xcconfig`. It adds the "Access Wi-Fi Information" entitlement
(Xcode enables the capability on your App ID) and makes the "Current Wi-Fi network" toggle available in Settings →
Sensors and events.

</details>

### 2. Connect it to Pulse

In the app, open **Settings → Pulse endpoint**:

| Field | Example |
|---|---|
| Publish URL | `https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.my-phone` |
| Header name | `Authorization` |
| Value | `Bearer pulse_xxxxxxxx_…` (stored only in the Keychain) |

The URL is the complete publish URL, subject included; the app never builds subjects itself. **Check server** calls
Pulse's unauthenticated health endpoint and sends nothing; **Publish test event…** sends one real event after you
confirm. See [docs/PULSE_INTEGRATION.md](docs/PULSE_INTEGRATION.md) for the full contract.

### 3. Choose what to collect

Turn on **Collect telemetry** on the dashboard, then pick sources under **Settings → Sensors and events**. iOS asks
for each permission only when you enable something that needs it: "When In Use" location first, "Always" only for
background collection or geozones.

### 4. Use the data

Events land on your Pulse subject. To keep live values such as "current location", "at home", "battery" or "today's
steps", [docs/PULSE_STATES_TERRAFORM.md](docs/PULSE_STATES_TERRAFORM.md) has a ready-made Terraform configuration
that turns the events into Pulse states.

## How well it works in the background

iOS decides when a suspended app may run, so read this before relying on the app:

- With "Always" location and background collection on, location keeps flowing while you move.
- In the low-power profile, the app sleeps until a significant change, visit or zone event wakes it.
- **A force-quit app is not relaunched** by iOS location events until you open it again.
- Background app refresh is opportunistic; heartbeats show when the app actually ran, and gaps are never back-filled.

The details, and what each mechanism guarantees, are in
[docs/BACKGROUND_AND_CAPABILITIES.md](docs/BACKGROUND_AND_CAPABILITIES.md).

## Development

```sh
# Core logic (queue, delivery, encoding, policies, geocoding, zones, Health catalog). macOS, no simulator needed.
swift test --package-path Packages/PulseExporterKit

# App: hosted tests and UI smoke tests
xcodebuild -project PulseExporter.xcodeproj -scheme PulseExporter \
  -destination 'platform=iOS Simulator,name=iPhone 17' test CODE_SIGNING_ALLOWED=NO

# Optional live test against your Pulse server (publishes 3 events and retries 1)
PULSE_TEST_URL='https://pulse.example.com/api/v1/publish/evt.ios-test.device.telemetry.ci' \
PULSE_TEST_AUTH='Bearer pulse_…' \
swift test --package-path Packages/PulseExporterKit --filter LivePulse
```

| Path | Contents |
|---|---|
| `Packages/PulseExporterKit` | `PulseExporterCore`: everything that can be tested without a device, with no Apple-UI types |
| `PulseExporter/` | The SwiftUI app: sensors (Core Location, Core Motion, HealthKit, MapKit…), Keychain, background tasks, UI |
| `PulseExporterTests/`, `PulseExporterUITests/` | Hosted tests and UI smoke tests (in-memory store, no network) |
| `scripts/generate-health-catalog.py` | Regenerates the Health catalog and [docs/HEALTH_DATA.md](docs/HEALTH_DATA.md) from the SDK headers |
| `scripts/screenshots.sh` | Regenerates the screenshots above from demo data |

UI tests launch the app with `-ui-testing`: an in-memory database, settings and credential store, and a transport that
accepts every event without touching the network. See [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull
request.

## Documentation

| Document | Contents |
|---|---|
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) | Components, data flow, concurrency, persistence |
| [EVENT_SCHEMA.md](docs/EVENT_SCHEMA.md) | Wire format and every event type, with examples |
| [PULSE_INTEGRATION.md](docs/PULSE_INTEGRATION.md) | Pulse contract, response handling, delivery guarantees |
| [BACKGROUND_AND_CAPABILITIES.md](docs/BACKGROUND_AND_CAPABILITIES.md) | Background execution, adaptive mode, geozones, iPad notes |
| [GEOCODING.md](docs/GEOCODING.md) | Reverse geocoding, nearby places, cache and provenance |
| [HEALTH_DATA.md](docs/HEALTH_DATA.md) | Every Health data type and the keys it produces |
| [PULSE_STATES_TERRAFORM.md](docs/PULSE_STATES_TERRAFORM.md) | Turning the events into Pulse states with Terraform |
| [DECISIONS.md](docs/DECISIONS.md) | Design decisions and the alternatives considered |
| [DEVICE_TEST_PLAN.md](docs/DEVICE_TEST_PLAN.md) | Scenarios that need a physical device |
| [CHANGELOG.md](CHANGELOG.md) | Release notes |

## Contributing and security

Bug reports and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md) and the
[code of conduct](CODE_OF_CONDUCT.md). Please report vulnerabilities privately as described in
[SECURITY.md](SECURITY.md).

## License

[Apache License 2.0](LICENSE). See also [NOTICE](NOTICE).

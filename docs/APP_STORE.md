# App Store listing

The App Store Connect metadata for Pulse Exporter, kept here so it changes together with the app. Field limits are
Apple's; `scripts/check-app-store-metadata.py` checks them. The URLs point to the project website, built from
`website/` and published to GitHub Pages by `.github/workflows/pages.yml`.

## App information

| Field | Value |
|---|---|
| Name | Pulse Exporter |
| Subtitle | Telemetry to your own server |
| Bundle ID | `io.github.aurimasniekis.PulseExporter` |
| Primary category | Utilities |
| Secondary category | Developer Tools |
| Content rights | Contains no third-party content |
| Age rating | 4+ (every questionnaire answer "None" / "No") |
| Price | Free |
| Privacy policy URL | <https://aurimasniekis.github.io/swift-pulse-ios-exporter/privacy> |
| Support URL | <https://aurimasniekis.github.io/swift-pulse-ios-exporter/support> |
| Marketing URL | <https://aurimasniekis.github.io/swift-pulse-ios-exporter/> |
| Copyright | 2026 Aurimas Niekis |

## Promotional text

<!-- field: promotionalText, max 170 -->
```text
Send your iPhone's location, motion, Health summaries and device state to a server you run. No cloud in between, no analytics, and every event can be inspected.
```

## Keywords

<!-- field: keywords, max 100 -->
```text
telemetry,location,self-hosted,webhook,geofence,gps,logger,health,nats,tracker,home automation
```

## Description

<!-- field: description, max 4000 -->
```text
Pulse Exporter sends your iPhone's and iPad's telemetry to a server you run yourself. It records location, motion, device state and, if you choose, a daily Apple Health summary, keeps every event in a durable queue on the device, and delivers them one at a time to the HTTPS endpoint you configure. There is no cloud service in between, no account, no analytics and no third-party SDKs.

It is built for Pulse, an open-source event bus, and works with any server that accepts a JSON POST with a header for authentication.

WHAT IT RECORDS
Every source is off until you turn it on.
• Location: fixes with accuracy, altitude, speed and course, visits, and an optional barometer reading.
• Geozones: up to 20 circular zones. Place them anywhere by tapping the map, searching for a place or pasting coordinates, and get an event when you arrive or leave.
• Motion: walking, running, cycling and driving, plus steps, distance and floors, including today's totals.
• Apple Health: an optional once-a-day summary of the Health data types you pick. The app only reads Health data and never writes to it.
• Device: battery and charging, Low Power Mode, thermal state, network changes, the current Wi-Fi network and app lifecycle.
• Places: if you allow it, Apple Maps adds the address and up to 10 nearby places to a location.

RELIABLE DELIVERY
• Events are stored on the device and survive relaunches, restarts and days offline.
• One request at a time, oldest first, with retries, backoff and an idempotency key so the server can drop duplicates.
• Authentication errors stop delivery at once instead of retrying, and rejected events stay visible.
• Open any event to see the exact JSON that was sent and every delivery attempt.

BATTERY-AWARE
An adaptive mode switches between low-power, balanced, driving and high-accuracy tracking based on charging, driving, battery level, Low Power Mode and temperature. Fixed presets are available too.

PRIVATE BY DESIGN
Your data goes only to the endpoint you enter. The server credential is kept in the Keychain. The developer runs no server and receives nothing. The app is open source under the Apache 2.0 license.

WHAT YOU NEED
A server that accepts the events, such as a Pulse instance, and its URL and token. Without a server the app still records events and shows them on the device.

Continued use of location in the background can reduce battery life.
```

## What's new

Not shown for a first release. For later versions, use the version's section of [CHANGELOG.md](../CHANGELOG.md).

## Screenshots

Generated from the app's demo data (a synthetic walk; no real locations) with:

```sh
OUT_DIR=build/app-store/iphone-6.9 scripts/screenshots.sh "iPhone 18 Pro Max" 0
OUT_DIR=build/app-store/ipad-13 scripts/screenshots.sh "iPad Pro 13-inch (M5)" 0
```

Upload order: dashboard, map, zone-editor, events, event-detail. App Store Connect scales the 6.9-inch iPhone and
13-inch iPad sets down to the smaller display sizes.

## App privacy (nutrition labels)

Answer **"No, we do not collect data from this app"**. Apple counts data as collected when it is sent off the device
in a way the developer (or its partners) can access. Pulse Exporter sends data only to the server the user configures,
and the developer runs no server; Apple Maps lookups are platform services. `PRIVACY.md` and the privacy manifest
describe every data flow in detail. If App Review asks, the conservative alternative is to declare precise location,
coarse location, health, fitness and device ID as collected for App Functionality, not linked to identity and not used
for tracking, which matches the privacy manifest.

## App Review notes

```text
Pulse Exporter sends telemetry to a server the user runs (for example a self-hosted Pulse event bus). The developer runs no server.

Testing without a server: the app records and shows events locally. Turn on "Collect telemetry" on the Dashboard and allow location, then see the events on the Dashboard and in the Events tab; tap an event to see its JSON. Settings → Geozones → + creates a zone anywhere. Motion, Health, battery and Wi-Fi are under Settings → Sensors and events.

Background location: used only when the user turns on background collection, to keep recording location, visits and geozone entries and exits.

HealthKit: read-only. When the user turns on the daily Health summary and picks data types, the app reads them once a day and sends a summary to the user's own server. It never writes to Health.

Wi-Fi information: shows the network the device is joined to (SSID/BSSID), only when the user turns it on.
```

If a test endpoint and token are provided for review, add them in the "Sign-in information" fields in App Store
Connect, never in this file.

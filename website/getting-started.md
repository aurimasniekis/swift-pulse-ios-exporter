# Get started

Pulse Exporter runs on iPhone and iPad with iOS or iPadOS 26.0 or later. It sends events to a server you run, such
as a [Pulse](https://github.com/aurimasniekis/go-pulse) instance.

## 1. Install the app

The App Store release is being prepared. Until it is available, build the app from source with Xcode; a free Apple ID
is enough, but then the app has to be re-installed every 7 days. The steps are in the
[README](https://github.com/aurimasniekis/swift-pulse-ios-exporter#getting-started).

## 2. Connect it to your server

In the app, open **Settings → Pulse endpoint**:

| Field | Example |
|---|---|
| Publish URL | `https://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.my-phone` |
| Header name | `Authorization` |
| Value | `Bearer pulse_xxxxxxxx_…` (stored only in the Keychain) |

The URL is the complete publish URL, subject included; the app never builds subjects itself. **Check server** calls
Pulse's unauthenticated health endpoint and sends nothing. **Publish test event…** sends one real event after you
confirm. The [Pulse integration](/docs/pulse-integration) page has the full contract.

Without a server the app still records events and shows them on the device. When you add an endpoint later, it asks
whether to send those earlier events or delete them; it never re-routes data on its own.

## 3. Choose what to collect

Turn on **Collect telemetry** on the dashboard, then pick sources under **Settings → Sensors and events** and
a tracking mode under **Settings → Tracking mode**. iOS asks for each permission only when you turn on something that needs it: "While Using" location first, "Always" only for background
collection or geozones, Motion and Health only when you enable them.

- **Geozones**: Settings → Geozones → **+**, or the Zones menu on the map. Tap the map, search for a place, or paste
  coordinates or a map link.
- **Apple Health**: Settings → Sensors and events → **Daily Health summary**. Pick the data types; the app reads them once
  a day and never writes to Health. See [Apple Health data](/docs/health-data).
- **Places**: Settings → **Reverse geocoding**. Turn it on to add the address and nearby places to locations. See
  [Places and geocoding](/docs/geocoding).

## 4. Know what iOS allows in the background

iOS decides when a suspended app may run:

- With "Always" location and background collection on, location keeps flowing while you move.
- In the low-power profile, the app sleeps until a significant change, visit or zone event wakes it.
- **A force-quit app is not relaunched** by location events until you open it again.
- Background refresh is opportunistic; heartbeats show when the app actually ran, and gaps are never back-filled.

The details are in [Background behaviour](/docs/background).

## 5. Use the data

Events land on your Pulse subject. To keep live values such as "current location", "at home", "battery" or "today's
steps", [Pulse states with Terraform](/docs/pulse-states-terraform) has a ready-made configuration.

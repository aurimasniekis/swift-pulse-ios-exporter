# Privacy

Pulse Exporter is a tool you point at **your own** Pulse server. The authors do not operate a server and receive no data.

## Collected (only when enabled)

| Data | Source | Default |
|---|---|---|
| Precise location samples, visits | Core Location | off until you enable collection |
| Geozone entry/exit | `CLMonitor` | only for zones you create |
| Motion activity, step summaries | Core Motion | off |
| Air pressure, relative and barometric altitude | Core Motion (`CMAltimeter`) | off |
| Daily values from Apple Health for the data the user selects (any HealthKit type: activity, heart, sleep, vitals, body, nutrition, symptoms, reproductive health, workouts, state of mind…) | HealthKit, read-only | off; Health permission sheet per selected type |
| Battery level/state, Low Power Mode, thermal state | UIKit / ProcessInfo | on when collecting |
| Network path (type, expensive, constrained — no addresses) | Network framework | on when collecting |
| App lifecycle, permission changes, tracking profile changes | the app | on when collecting |
| Current Wi-Fi SSID/BSSID | NetworkExtension | off; needs entitlement |
| Address of some locations, and nearby place names | Apple MapKit (sends coordinates to Apple) | off; explicit consent |
| Random installation ID, optional device label, app/OS version, device category | the app | always on events |

Never collected: advertising identifier, contacts, photos, microphone, camera, raw accelerometer, gyroscope or
Bluetooth data, and no Health data beyond the daily summary of the types you select (read-only; the app never writes
to Health).

## Where data goes

- To the single endpoint you configure, over HTTPS (plain http only for local development hosts when you allow it).
- To Apple, if you enable reverse geocoding (coordinates only, for the address and, with Nearby places on, the
  nearby points-of-interest search).
- To Apple, when you search for a place in the zone editor (the text you type and the visible map area).
- Nowhere else: no analytics, crash reporters, or third-party SDKs.

## Health data

- Read only for the data types you select, summarised once a day, and sent only to the endpoint you configure.
- Never written to Health, never used for advertising or marketing, never sold, and never stored in iCloud.
- Turning the Health summary off, or removing the app's access in the Health app, stops it at once.

## On the device

- Queue database in Application Support, `completeUntilFirstUserAuthentication` file protection, excluded from backups.
- Credential in the Keychain (`AfterFirstUnlockThisDeviceOnly`, not synced, not backed up).
- Map trail is in memory only.
- Settings → Storage and data → *Delete all local data* removes queue, failed events, delivery history, counters,
  address cache and zones. *Reset installation ID* starts a new random ID. Uninstalling removes everything.

## Privacy manifest

`PulseExporter/Resources/PrivacyInfo.xcprivacy` declares:
- Required-reason APIs: UserDefaults `CA92.1` (app settings), disk space `E174.1` (refuse writes before the disk is full),
  system boot time `35F9.1` (monotonic clock for elapsed-time measurement).
- Collected data types: precise and coarse location, health, fitness, device ID, other diagnostic data — not linked,
  not tracking, purpose App Functionality. Because data goes to a user-operated server rather than the developer, whether
  this counts as "collection" for App Store labels is a judgement call for whoever distributes the app; the manifest
  errs on the side of declaring.
- `NSPrivacyTracking: false`, no tracking domains.

## Contact and changes

Questions about privacy: open an issue at <https://github.com/aurimasniekis/swift-pulse-ios-exporter/issues>. Report
security problems as described in [SECURITY.md](SECURITY.md). Changes to this policy are recorded in the repository's
history.

Last updated: 31 December 2026.

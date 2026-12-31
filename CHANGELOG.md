# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org/).
The wire format has its own version (`schema_version`, see [docs/EVENT_SCHEMA.md](docs/EVENT_SCHEMA.md)).

## [Unreleased]

## [0.3.0] - 2026-12-31

### Added

- Project website (VitePress, GitHub Pages) at <https://aurimasniekis.github.io/swift-pulse-ios-exporter/>. It
  publishes the privacy policy, support page, guides and the existing docs from the same Markdown files.
- App Store listing in `docs/APP_STORE.md`, checked by `scripts/check-app-store-metadata.py`;
  `scripts/screenshots.sh` can write full-resolution App Store screenshots (`OUT_DIR`, width `0`).
- `scripts/testflight.sh` archives a Release build and uploads it to App Store Connect for TestFlight (paid developer
  accounts).

### Changed

- Wi-Fi network collection is enabled with one setting, `PULSE_WIFI_INFO = YES` in `Config/Signing.local.xcconfig`,
  which selects the entitlement and the in-app flag together (previously two separate edits).

### Fixed

- Corrected menu names in the docs (sources, Health and Wi-Fi are under Settings → Sensors and events).
- App Store Connect rejected uploads because the HealthKit capability requires a Health write purpose string. The app
  still only reads Health data; the new string says so.

## [0.2.0] - 2026-12-16

### Added

- Geozones can be created anywhere, before you visit them: tap **Add zone on the map** and tap the spot, or use
  **New zone…** (map) or **+** (Settings → Geozones) to search for a place or address, or paste coordinates or a
  map link (Apple Maps and Google Maps links with a coordinate).
- The zone editor has a map: tap to move the center of new or existing zones, with the radius shown live. Radius
  goes up to 5 km in the editor.
- Tapping a zone's pin on the map opens it for editing.
- Zones placed on the map get a suggested name from Apple Maps when reverse geocoding is on.

### Changed

- CI actions updated (`actions/checkout` 7, `actions/upload-artifact` 7).

## [0.1.0] - 2026-12-16

First public release.

### Collection

- Location samples with accuracy, altitude, speed and course; visits; significant-change wakes.
- Optional barometer reading (pressure, relative altitude) attached to location samples.
- Geozones (up to 20) with entry and exit detected from the app's own location fixes and from `CLMonitor`, whichever
  sees the crossing first (`detected_by`).
- Motion activity changes; pedometer summaries with today's steps, distance and floors.
- Optional daily Apple Health summary for any selected HealthKit type (about 190), generated from the SDK headers.
- Battery, Low Power Mode, thermal state, network path, app lifecycle, permission changes and heartbeats; optional
  current Wi-Fi network with a paid developer account.

### Enrichment

- Reverse geocoding with MapKit as separate `location.geocoded` events, with a bounded spatial cache and full
  provenance.
- Up to 10 nearby points of interest per geocoded fix, sorted by distance, plus the geozones containing the fix.

### Delivery

- Durable Core Data queue with file protection; at-least-once delivery, one event per request, oldest first.
- Exponential backoff with jitter, `Retry-After`, immediate stop on `401`, no redirects, visible failed list.
- Destination binding: events are never re-routed to a new endpoint without the user's decision.

### App

- Adaptive tracking profiles (charging, driving, battery, Low Power Mode, thermal state) and fixed presets.
- Dashboard, map with the recorded trail and zones, event inspector with the exact JSON body, settings for every
  source, diagnostics export and local data deletion.

[Unreleased]: https://github.com/aurimasniekis/swift-pulse-ios-exporter/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/aurimasniekis/swift-pulse-ios-exporter/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/aurimasniekis/swift-pulse-ios-exporter/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/aurimasniekis/swift-pulse-ios-exporter/releases/tag/v0.1.0

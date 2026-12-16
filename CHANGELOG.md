# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [Semantic Versioning](https://semver.org/).
The wire format has its own version (`schema_version`, see [docs/EVENT_SCHEMA.md](docs/EVENT_SCHEMA.md)).

## [Unreleased]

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

[Unreleased]: https://github.com/aurimasniekis/swift-pulse-ios-exporter/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/aurimasniekis/swift-pulse-ios-exporter/releases/tag/v0.1.0

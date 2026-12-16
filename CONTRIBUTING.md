# Contributing

Thanks for helping improve Pulse Exporter. Bug reports, documentation fixes and pull requests are all welcome.

## Before you start

- For anything bigger than a small fix, open an issue first so we can agree on the approach.
- Security problems: do **not** open a public issue; follow [SECURITY.md](SECURITY.md).
- Everyone taking part is expected to follow the [code of conduct](CODE_OF_CONDUCT.md).

## Setting up

You need a Mac with Xcode 26.3 or later and the iOS 26.2 platform. No other tools or dependencies are required.

```sh
git clone https://github.com/aurimasniekis/swift-pulse-ios-exporter.git
cd swift-pulse-ios-exporter
swift test --package-path Packages/PulseExporterKit
open PulseExporter.xcodeproj
```

To run on a device, create `Config/Signing.local.xcconfig` as described in the [README](README.md#1-build-and-install).
It is git-ignored; never commit a team ID, provisioning profile or credential.

## Where code goes

- **`Packages/PulseExporterKit` (`PulseExporterCore`)**: queue, delivery, encoding, policies, geocoding, zones and the
  Health catalog. Anything that can be decided without a device belongs here, with tests that run on macOS with
  `swift test`. No UIKit, Core Location, Core Motion or HealthKit types in its public API.
- **`PulseExporter/`**: thin glue to Apple frameworks (`Sensors/`), the Keychain (`Security/`), the app model
  (`App/`) and SwiftUI (`UI/`). Convert framework objects to core value types where they arrive.
- New files are picked up automatically (synchronized folders): no project file edits are needed.

## Checks

Run both before opening a pull request; CI runs the same on iPhone and iPad simulators.

```sh
swift test --package-path Packages/PulseExporterKit
xcodebuild -project PulseExporter.xcodeproj -scheme PulseExporter \
  -destination 'platform=iOS Simulator,name=iPhone 17' test CODE_SIGNING_ALLOWED=NO
```

Simulator results say nothing about background behaviour. If your change touches location, motion, geozones,
background tasks or Health, say in the pull request what you tried on a real device (see
[docs/DEVICE_TEST_PLAN.md](docs/DEVICE_TEST_PLAN.md)).

## Rules

1. **Swift 6 language mode, no new warnings.** No force unwraps or `try!` in production code.
2. **Never log, persist or display the credential.** Route error and diagnostic text through `Redactor`.
3. **Wire format changes** update [docs/EVENT_SCHEMA.md](docs/EVENT_SCHEMA.md) and the encoding tests. Adding an
   optional field is fine; removing or renaming one is a breaking change that bumps `schema_version`.
4. **Missing values are omitted, never sent as `0`**, and units go in field names (`_m`, `_s`, `_mps`).
5. **Core Data model changes** add a new model version (never edit a shipped one) with a migration test.
6. **Health catalog changes** go through `scripts/generate-health-catalog.py`, which regenerates both the Swift
   catalog and [docs/HEALTH_DATA.md](docs/HEALTH_DATA.md). Don't edit the generated files by hand.
7. **Be honest in docs.** Say what was verified and how; don't describe behaviour iOS doesn't guarantee as certain.

## Commits and pull requests

- Use [Conventional Commits](https://www.conventionalcommits.org/): `feat(zones): …`, `fix(delivery): …`,
  `docs: …`.
- Keep pull requests focused, and add an entry under *Unreleased* in [CHANGELOG.md](CHANGELOG.md) for user-visible
  changes.
- Screenshots in the README come from demo data: `scripts/screenshots.sh` regenerates them.

## License

By contributing, you agree that your contributions are licensed under the [Apache License 2.0](LICENSE).

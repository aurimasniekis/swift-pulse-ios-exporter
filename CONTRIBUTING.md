# Contributing

1. Keep platform-neutral logic in `Packages/PulseExporterKit` with tests; keep Apple-framework glue thin in the app.
2. Run `swift test --package-path Packages/PulseExporterKit` and the Xcode test scheme before opening a PR.
3. Swift 6 language mode, no new warnings. No force unwraps or `try!` in production code.
4. Never log or persist the credential; route messages through `Redactor`.
5. Wire format changes: update `docs/EVENT_SCHEMA.md` and the golden test; breaking changes bump `schema_version`.
6. Core Data model changes: add a new `ModelVersion` (never edit a shipped one) and a migration test.
7. New files are picked up automatically (synchronized folders); no project file edits needed.

By contributing you agree that your contributions are licensed under the Apache License 2.0.

# Design decisions

## Store: Core Data with a programmatic model

- **Chosen** over SwiftData and raw SQLite.
- **Why:**
  - explicit `NSPersistentStoreFileProtectionKey`
  - `NSStagedMigrationManager`
  - transactional saves on a private context
  - access to SQLite error codes, so a full disk (`SQLITE_FULL`) and a locked file (`SQLITE_AUTH`) can be told apart
    from corruption
- **Why the model is built in code:** a programmatic model avoids `.xcdatamodeld` processing, so the store is tested
  with plain `swift test`.
- **Rejected alternatives:**
  - SwiftData offers less control over file protection and error classification.
  - Raw SQLite would mean hand-writing migrations and the concurrency wrapper.

## File protection: `completeUntilFirstUserAuthentication`

`complete` would make the queue unreadable while the device is locked. Background location wakes would then be unable
to persist events, and the queue could not drain overnight. The chosen level protects data at rest until the first
unlock after boot, which is the standard tradeoff for background-collecting apps. Before the first unlock, events are
buffered in memory, as described in BACKGROUND_AND_CAPABILITIES.md.

## One event per request, single in-flight

This is required by the specification and by Pulse's idempotency model. A single in-flight request makes ordering and
failure attribution simple: the head event is always the one that failed. Pulse's batch endpoint is not used.

## The configured URL is the complete publish URL

The user (or the Pulse operator) decides the subject. The app does not template subjects, so routing stays a server
concern. The event type is still visible to consumers through `Ce-Type` and the body's `type`.

## 401 blocks immediately

Pulse bans an IP after 5 authentication failures in 10 minutes, and a ban affects every client behind the same IP.
Automatic retries of a 401 could therefore cause a lockout, so the worker stops and waits for the user.

## Three consecutive 4xx rejections block

One `400`/`422` is probably a bad event, which goes to *failed*. Three in a row is almost certainly a configuration
problem, such as an invalid subject. Moving the whole queue into *failed* in that case would be worse than stopping.

## No eviction, refuse new events at the limit

The specification forbids silent eviction. Dropping the oldest data hides loss. Refusing new events at least makes
the loss visible and counted.

## Destination binding with explicit re-routing

Events are bound at enqueue to a fingerprint of the URL and header name. Sending a backlog collected for server A to a
newly configured server B might leak data to the wrong place, so it requires a user decision.

## No background `URLSession`

Background sessions are designed for large independent transfers. Ordered, one-at-a-time delivery needs the app to
run between requests anyway, and a background session would duplicate retry logic outside our control. The app uses
legitimate background execution: location wakes, `beginBackgroundTask` and BGTaskScheduler.

## MapKit only for geocoding

The deployment target is iOS 26, which provides `MKReverseGeocodingRequest`. `CLGeocoder` is deprecated in 26, so
there is no fallback path.

## No third-party dependencies

The app has no dependencies beyond Apple frameworks. That keeps the supply-chain and privacy surface minimal.

## Reference apps

OwnTracks (MIT) and Overland (Apache-2.0) were consulted for *patterns only*, such as which Core Location mechanisms
are used for background tracking. No code was copied.

## Hand-written Xcode project

XcodeGen and Tuist are not used, because they would add a tool dependency. The project uses Xcode 16+ synchronized
folders, so adding a file never requires editing `project.pbxproj`.

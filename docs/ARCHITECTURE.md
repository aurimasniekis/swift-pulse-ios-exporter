# Architecture

```
┌──────────────────────────── App target (SwiftUI, MainActor by default) ────────────────────────────┐
│  UI: Onboarding · Dashboard · Map (+ zone editor) · Events/Queue · Settings · Diagnostics         │
│                                   │ observes                                                      │
│  AppModel (composition root, @Observable) ── AppModel+Collection / +Delivery / +Zones / +Lifecycle│
│        ▲ callbacks                                                                                │
│  Sensors: LocationProvider (CLLocationManager, CLServiceSession, CLBackgroundActivitySession)     │
│           MotionProvider (CMMotionActivityManager, CMPedometer) · BarometerProvider (CMAltimeter) │
│           HealthProvider (HealthKit, read-only) · DeviceStateProvider · WiFiInfoProvider          │
│           NetworkPathProvider (NWPathMonitor) · GeozoneMonitor (CLMonitor)                        │
│           MapKitReverseGeocoder (MKReverseGeocodingRequest, MKLocalPointsOfInterestRequest)       │
│           AdaptiveProfileController                                                               │
│  Security: KeychainSecretStore      BackgroundTasks (BGTaskScheduler)                             │
└───────────────────────────────────────────┬───────────────────────────────────────────────────────┘
                                            │ value types only (no Apple framework types)
┌─────────────────────────── PulseExporterCore (local Swift package) ────────────────────────────────┐
│ Recording: EventRecorder (actor) · LocationFilter · HeartbeatPolicy · AdaptiveProfileEngine        │
│            HealthSyncPlanner                                                                       │
│ Health:    HealthCatalog (generated from the SDK) · Category/Sleep aggregators                     │
│ Store:     PersistentStack (Core Data, programmatic model, staged migration) · EventStore (actor)   │
│ Delivery:  DeliveryWorker (actor, single in-flight) · BackoffPolicy · WakeSignal                   │
│ Pulse:     ConfigurationValidator · PulseEventAdapter · PulseHTTPClient · ResponseClassifier       │
│ Geocoding: GeocodingCoordinator (actor) · GeocodeCacheStore · SpatialKey · NearbyPlace             │
│ Geozones:  ZoneReconciler · ZoneFixClassifier · ZoneTransitionDecider · GeozoneStore               │
│ Diagnostics: Redactor · DiagnosticsReport    Config: AppSettings · SettingsStore · SecretStore     │
└────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

The core package depends only on Foundation, Core Data, CryptoKit, OSLog and Synchronization. It builds and tests on
macOS (`swift test`), so the logic that matters most is covered by fast, deterministic tests:

- ordering, retries, backoff and failure policy
- encoding and migrations
- adaptive rules, geocoding throttling and caching, nearby places, and zone reconciliation and detection
- the Health catalog, day planning and aggregation

The test clock and sleeper are injected, so no test waits for real backoff time.

## Data flow

1. A sensor callback creates an `EventDraft` (id, `occurredAt`, typed payload, capture context).
2. `EventRecorder` stamps it (installation id, label, producer, `recordedAt`, destination fingerprint) and calls
   `EventStore.enqueue`. That one Core Data save inserts the row, allocates the next `sequence` and updates counters.
   Observers are notified only after the save succeeds.
   - If the database is locked (before the first unlock after a reboot), events wait in a bounded in-memory buffer
     (1,000) and are flushed in order once it opens.
   - Refusals for a full queue, low disk space or a full disk are counted and shown.
3. The recorder's observer wakes the `DeliveryWorker`, which runs one loop:
   1. Check whether it is paused, suspended, blocked or not configured.
   2. Take the oldest pending event for the current destination.
   3. Check the network.
   4. Send.
   5. Classify the response: deliver, retry, dead-letter or block.
   6. Persist the outcome and the delivery log.
4. Location events that pass the geocoding thresholds are offered to `GeocodingCoordinator`. Its result (address,
   nearby places, containing zones) becomes a separate `location.geocoded` event that goes back through the recorder.
5. Every clear location fix is also checked against the geozones (`ZoneFixClassifier`), alongside `CLMonitor`
   reports. A crossing becomes one `zone.transition`, from whichever source sees it first.
6. On the heartbeat and when the app comes to the foreground, `HealthSyncPlanner` decides which finished days are
   due. `HealthProvider` reads them with HealthKit statistics and sample queries, and each day becomes one
   `health.daily_summary`.

## Concurrency

- Swift 6 language mode with complete concurrency checking. The app target uses `MainActor` default isolation and
  approachable concurrency.
- Each stateful core component is an actor. `EventStore` owns a single private-queue `NSManagedObjectContext`.
  Every operation is one `performAndWait` block that either saves or rolls back.
- Values crossing actors are `Sendable` value types. Apple framework objects (`CLLocation`, `MKMapItem`,
  `CMMotionActivity`) are converted to core value types on the main actor where they arrive.
- `WakeSignal` merges wake-ups (new event, network change, foreground, background task, configuration change) into a
  single pending reason. The worker never spins: every wait is either a timer from the injected sleeper or a wake-up.

## Persistence

`PersistentStack` builds the Core Data model in code (`ModelBuilder.v1()`), with no `.xcdatamodeld`, so it works in
SwiftPM. Model versions are listed in `ModelVersions.all`. Migrations run through `NSStagedMigrationManager`, one
lightweight stage per consecutive pair. A test migrates a populated v1 store to a synthetic v2.

| Entity | Purpose |
|---|---|
| `QueuedEvent` | The queue; indexed on (status, destination, occurredAtMicros, sequence) |
| `Meta` | Sequence counter and lifetime counters |
| `DeliveryLogEntry` | Recent attempts; trimmed to 500 |
| `GeocodeCacheEntry` | Bounded LRU cache with a TTL |
| `Zone` | Geozones |

- **File protection:** `completeUntilFirstUserAuthentication` (see DECISIONS.md). The store is excluded from backups.
- **Unreadable databases:** a corrupt store is moved aside as `telemetry-unreadable-<timestamp>.sqlite` and recreated,
  and the event is reported on the Diagnostics screen. A store that is merely *locked* (protected data unavailable) is
  never touched.

## Security boundaries

- The credential lives only in the Keychain (`AfterFirstUnlockThisDeviceOnly`). It is read into the
  `EndpointBox` held in memory and attached to each request.
- `Redactor` scrubs every error message, problem detail and diagnostics string. It removes the configured secret,
  `pulse_…` tokens, Bearer/Basic values, secret-looking query parameters and URL user info.
- Redirects are refused, so a credential can never be forwarded to another origin.

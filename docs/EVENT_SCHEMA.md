# Event schema (v1)

Every request body is one JSON object. Keys are `snake_case` and emitted in sorted order, so the same event always
produces the same bytes. Timestamps are RFC 3339 in UTC with exactly six fractional digits, for example
`2026-12-15T17:45:01.004809Z`.

## Envelope

| Field | Type | Notes |
|---|---|---|
| `schema` | string | Always `pulse-ios-exporter/event` |
| `schema_version` | int | `1`. Incremented on breaking changes; additive fields do not bump it |
| `event_id` | string | UUID, lowercase. Equal to the `Idempotency-Key` header. Stable across retries |
| `type` | string | See [Event types](#event-types) |
| `occurred_at` | timestamp | When the observation happened (for example the location fix time). Use this for analysis |
| `recorded_at` | timestamp | When the app recorded the event |
| `sequence` | int | Increases strictly per installation; allocated in the same database transaction as the insert. `0` only for connection-test events, which are not queued |
| `installation_id` | string | Random UUID per app install. Resettable; not an advertising or device identifier |
| `device_label` | string? | Optional user-chosen label |
| `app` | object | `{version, build}` |
| `os` | object | `{name, version}` |
| `device` | object | `{category}`: `phone`, `pad`, `mac`, `unknown` |
| `context` | object | Interpretation aids (all optional): `location_authorization` (`not_determined`/`restricted`/`denied`/`when_in_use`/`always`), `location_accuracy` (`full`/`reduced`), `motion_authorization`, `app_state` (`foreground`/`background`), `tracking_profile` |
| `data` | object | Type-specific payload |

### Conventions

- **Units are part of the field name**:
  - `_m`: metres
  - `_mps`: metres per second
  - `_deg`: degrees
  - `_s`: seconds
  - `_percent`: 0–100
- **Missing measurements are omitted, never sent as `0`.** When an omission needs explaining, `data.unavailable`
  maps the field to a reason, for example `{"altitude": "invalid_vertical_accuracy"}`.
- **Attached earlier observations carry their own time and age.** Examples are a last-known location in a heartbeat
  and a cached address on a location sample. Each has its own `observed_at`/`fetched_at` and `age_s`, so it cannot be
  mistaken for an event-time measurement.

## Example

The exact bytes for this example are locked by `EncodingTests.wireBodyMatchesDocumentedSchema`. They are shown here
pretty-printed:

```json
{
  "app": { "build": "7", "version": "1.0" },
  "context": { "app_state": "background", "location_accuracy": "full", "location_authorization": "always" },
  "data": {
    "altitude_m": 112.5, "horizontal_accuracy_m": 12, "latitude": 54.6872, "longitude": 25.2797,
    "speed_accuracy_mps": 0.5, "speed_mps": 1.2, "trigger": "standard", "vertical_accuracy_m": 4
  },
  "device": { "category": "phone" },
  "device_label": "test phone",
  "event_id": "6f9619ff-8b86-d011-b42d-00cf4fc964ff",
  "installation_id": "install-1",
  "occurred_at": "2026-12-15T17:45:01.004809Z",
  "os": { "name": "iOS", "version": "26.0" },
  "recorded_at": "2026-12-15T17:45:03.504809Z",
  "schema": "pulse-ios-exporter/event",
  "schema_version": 1,
  "sequence": 42,
  "type": "location.sample"
}
```

Headers sent with this event:

- `Ce-Type: iosexporter.location.sample.v1`
- `Ce-Source: pulse-ios-exporter`
- `Idempotency-Key: 6f9619ff-8b86-d011-b42d-00cf4fc964ff`

## Event types

Each type travels with `Ce-Type: iosexporter.<type>.v1`.

### Location

**`location.sample`**: a filtered location fix.

| Field | Type | Notes |
|---|---|---|
| `trigger` | string | `standard`, `significant_change` or `one_shot` |
| `latitude`, `longitude` | number | |
| `horizontal_accuracy_m` | number | |
| `altitude_m`, `ellipsoidal_altitude_m`, `vertical_accuracy_m` | number? | Omitted when vertical accuracy is invalid |
| `speed_mps`, `speed_accuracy_mps` | number? | |
| `course_deg`, `course_accuracy_deg` | number? | |
| `floor` | int? | |
| `simulated_by_software`, `produced_by_accessory` | bool? | From `CLLocationSourceInformation` |
| `cached_address` | object? | See [geocoding](GEOCODING.md) |
| `barometer` | object? | Only with barometer logging on; see below |
| `unavailable` | object? | |

`barometer` is the latest `CMAltimeter` reading when the fix was recorded. The sensor reports about once a second,
so readings are attached to location samples instead of being recorded as separate events.

| Field | Type | Notes |
|---|---|---|
| `pressure_kpa` | number? | Station pressure (not adjusted to sea level) |
| `relative_altitude_m` | number? | Height change since `relative_session_started_at`; the reference resets whenever logging restarts (for example after relaunch), so compare only samples with the same session start |
| `relative_session_started_at` | timestamp? | |
| `absolute_altitude_m`, `absolute_altitude_accuracy_m`, `absolute_altitude_precision_m` | number? | Barometric altitude above sea level (iOS fuses it with GPS); only on supported devices |
| `observed_at`, `age_s` | | When the reading was taken; readings older than 2 min are not attached |

**`location.visit`**: a visit from `CLVisit`.

| Field | Type | Notes |
|---|---|---|
| `kind` | string | `arrival` or `departure` |
| `latitude`, `longitude`, `horizontal_accuracy_m` | number | |
| `arrived_at`, `departed_at` | timestamp? | Omitted when iOS reports them as unknown |
| `cached_address` | object? | |

`occurred_at` is the departure time if known, otherwise the arrival time.

**`location.geocoded`**: an enrichment event emitted after a reverse-geocoding lookup.

| Field | Type | Notes |
|---|---|---|
| `original_event_id`, `original_event_type`, `original_occurred_at` | | The location event this enriches |
| `source_latitude`, `source_longitude`, `source_horizontal_accuracy_m` | number | |
| `completed_at` | timestamp | Equals this event's `occurred_at` |
| `provider` | string | `apple.mapkit.reverse_geocoding` |
| `locale` | string? | |
| `cache_status` | string | `miss` (fresh lookup) or `hit` |
| `cache_fetched_at`, `cache_distance_m` | ? | Only when `cache_status` is `hit` |
| `place` | object? | `name`, `full_address`, `short_address`, `locality`, `locality_with_context`, `region`, `region_code`, `time_zone`, `nearby_places`, each optional. Absent when there was no address and no nearby place; holds only `nearby_places` when places were found but no address |
| `place.nearby_places` | array? | Named points of interest around the fix, **closest first**, at most 10 by default: `name`, `category` (snake_case, e.g. `cafe`, `public_transport`, `ev_charger`; omitted when MapKit has none), `latitude`, `longitude`, `distance_m` from the source coordinate. Absent when not looked up (turned off, fix worse than 50 m, or the lookup failed); `[]` means none were found within the search radius (150 m by default). These are candidates nearby, not a claim that the device is at one |
| `result_count` | int | Address results only |
| `zones` | string[]? | Names of the user's geozones that clearly contain the source coordinate (its whole accuracy circle is inside). Absent when none |

```json
"place": {
  "short_address": "Katedros a. 1, Vilnius",
  "locality": "Vilnius",
  "nearby_places": [
    {"name": "Caffeine", "category": "cafe", "latitude": 54.68581, "longitude": 25.28771, "distance_m": 18},
    {"name": "Katedra", "category": "public_transport", "latitude": 54.68612, "longitude": 25.28655, "distance_m": 64}
  ]
},
"zones": ["Home"]
```

**`zone.transition`**: a geozone was entered or left.

| Field | Type | Notes |
|---|---|---|
| `zone_id`, `zone_name` | string | `zone_id` is the zone's lowercase UUID, shown in Settings → Geozones → zone → Zone ID |
| `transition` | string | `enter` or `exit` |
| `center_latitude`, `center_longitude`, `radius_m` | number | |
| `previous_state` | string | |
| `detected_by` | string? | `location`: from the app's own location fixes; `monitor`: from iOS region monitoring (`CLMonitor`). Absent only in events queued by older builds |
| `distance_m`, `fix_accuracy_m` | number? | Only for `location`: the fix's distance from the zone centre and its horizontal accuracy |

`occurred_at` is the time of the fix (`location`) or the time Core Location reported (`monitor`). The first state
determination after a zone is created is never reported as a transition. Each crossing is reported once, by whichever
source sees it first: a late monitor report of a crossing already detected from a fix changes nothing.

### Motion

**`motion.activity`**: the primary activity changed and the new activity has held steady.

Core Motion re-reports its estimate many times a minute; on a still device it alternates between "no classification"
and "stationary, low confidence" every second or so. The app therefore:

- ignores updates with no classification,
- records a change of the most specific activity (automotive > cycling > running > walking > stationary > unknown)
  only after it has held for 20 s, or 60 s while the confidence is low,
- does not record confidence-only changes.

`occurred_at` is when the new activity first appeared, not when it was confirmed. Adaptive mode uses the same
stabilized stream.

| Field | Type | Notes |
|---|---|---|
| `activities` | string[] | `stationary`, `walking`, `running`, `cycling`, `automotive`, `unknown` |
| `confidence` | string | `low`, `medium` or `high` |

**`motion.pedometer`**: a step summary for `[interval_start, interval_end]`, which starts where the previous summary
ended, so intervals neither overlap nor leave gaps (the first covers the last hour; Core Motion keeps 7 days, so at
most 7 days are covered after a long pause). Summaries are made on foreground, background refresh and with each
heartbeat, and only when at least 5 minutes have passed.

| Field | Type | Notes |
|---|---|---|
| `interval_start`, `interval_end` | timestamp | |
| `steps` | int? | |
| `distance_m` | number? | |
| `floors_ascended`, `floors_descended` | int? | |
| `day_start` | timestamp? | Local midnight of the day `interval_end` falls in |
| `steps_today`, `distance_today_m`, `floors_ascended_today`, `floors_descended_today` | ? | Totals since `day_start`, measured by this iPhone only (Core Motion does not include Apple Watch steps) |

### Health

**`health.daily_summary`**: the Health data the user chose, for one finished local day, read from HealthKit (opt-in).
HealthKit merges iPhone, Apple Watch and other apps with the user's source priority, as the Health app does. A day is
sent once, at the first opportunity after 02:00 the next day (so Apple Watch data has synced), and missed days are
filled in up to 7 back. `occurred_at` is the end of the day.

| Field | Type | Notes |
|---|---|---|
| `date` | string | Local calendar day, `yyyy-MM-dd` |
| `time_zone` | string | Time zone the day was evaluated in |
| `day_start`, `day_end` | timestamp | 23 or 25 hours apart on daylight-saving changes |
| `metrics` | object | Key → number, unit in the key. A key is present only when the day had data for it |
| `resent` | bool? | `true` when the user sent the day again (for example after selecting more data); keep the newest summary per `date` |
| `source` | string | `healthkit` |
| `unavailable` | object? | `{"metrics": "no_samples_or_read_not_allowed"}` when nothing was returned; HealthKit never reveals whether reading was denied |

Every HealthKit data type in the SDK the app was built with can be selected (about 190; see
[HEALTH_DATA.md](HEALTH_DATA.md) for each one's keys). Keys are derived from the HealthKit identifier and its
canonical unit:

- **Summed types** (steps, distances, energy, nutrition…): `<name>_<unit>`, the day's total, e.g. `step_count`,
  `distance_walking_running_m`, `active_energy_burned_kcal`, `dietary_protein_g`.
- **Readings** (heart rate, weight, blood oxygen…): `<name>_avg_<unit>`, `<name>_min_<unit>`, `<name>_max_<unit>`
  over the day's samples, e.g. `heart_rate_avg_per_min`, `body_mass_max_kg`. Percentages are 0–100 (`_pct`).
- **Categories** (symptoms, mindful sessions, handwashing, heart notifications…): `<name>_count`, and
  `<name>_duration_min` when the samples have a duration (overlaps counted once); symptoms add `<name>_max_severity`
  (0 not present or unspecified, 1 mild, 2 moderate, 3 severe).
- **Sleep**: `sleep_asleep_min` (union of all asleep stages), `sleep_in_bed_min`, `sleep_awake_min`,
  `sleep_core_min`, `sleep_deep_min`, `sleep_rem_min`.
- **Workouts**: `workouts_count`, `workouts_duration_min`, `workouts_active_energy_kcal`, `workouts_distance_m`.
- **State of mind**: `state_of_mind_count`, `state_of_mind_valence_avg` / `_min` / `_max` (−1 very unpleasant to 1
  very pleasant).

Counts are whole numbers; other values are rounded to 6 significant digits. Sleep, sleeping wrist temperature and
breathing disturbances use the window 18:00 the evening before until 18:00 on the day, so a night counts toward the
morning it ends in. Overlapping sleep records from several sources are merged, never counted twice. Values recorded
late (for example a watch that syncs days later) are not re-sent automatically.

Example:

```json
"data": {
  "date": "2026-12-14", "time_zone": "Europe/Vilnius",
  "day_start": "2026-12-13T22:00:00.000000Z", "day_end": "2026-12-14T22:00:00.000000Z",
  "metrics": { "step_count": 8421, "distance_walking_running_m": 6120.52, "resting_heart_rate_avg_per_min": 54,
               "sleep_asleep_min": 431, "sleep_deep_min": 58 },
  "source": "healthkit"
}
```

### Device

**`device.battery`**: charge state changed, or the level moved at least 5 points.

| Field | Type | Notes |
|---|---|---|
| `level_percent` | number? | |
| `state` | string | `unknown`, `unplugged`, `charging` or `full` |

**`device.power_mode`**: `low_power_mode_enabled` (bool).

**`device.thermal`**: `state`, one of `nominal`, `fair`, `serious`, `critical`.

**`device.heartbeat`**: opportunistic; never back-filled for periods when the app was suspended.

| Field | Type | Notes |
|---|---|---|
| `trigger` | string | |
| `battery_level_percent`, `battery_state`, `low_power_mode_enabled`, `thermal_state` | ? | |
| `network_status` | string? | |
| `last_location` | object? | Includes `observed_at` and `age_s` |
| `last_activity` | object? | Includes `observed_at` and `age_s` |
| `pending_events` | int? | |
| `collection_enabled`, `upload_enabled` | bool | |

### Network

**`network.path`**: from `NWPathMonitor`, debounced by 2 seconds. This is a routing hint, not proof that the endpoint
can be reached.

| Field | Type | Notes |
|---|---|---|
| `status` | string | `satisfied`, `unsatisfied` or `requires_connection` |
| `interfaces` | string[] | |
| `is_expensive`, `is_constrained` | bool | |
| `supports_ipv4`, `supports_ipv6` | bool? | |

**`wifi.current`**: `ssid` and `bssid` (both optional) plus `unavailable`. Requires an entitlement, and only ever
describes the network the device is joined to.

### App and tracking

**`app.lifecycle`**: the app launched or changed state.

| Field | Type | Notes |
|---|---|---|
| `transition` | string | `launch`, `foreground`, `background` or `collection_started` |
| `launched_in_background` | bool? | `true` when no scene became active within 3 s of launch (a system relaunch, e.g. by a location event) |
| `launch_reason` | string? | `user` or `system`. iOS 26 no longer tells the app which location service woke it |

**`permission.changed`**: a permission changed.

| Field | Type | Notes |
|---|---|---|
| `permission` | string | `location`, `location_accuracy` or `motion` |
| `previous` | string? | |
| `current` | string | |

**`tracking.profile_changed`**: the tracking profile changed.

| Field | Type | Notes |
|---|---|---|
| `mode` | string | The configured preset, for example `adaptive` |
| `from` | string? | |
| `to` | string | `low_power`, `balanced`, `driving_balanced`, `high_accuracy` or `custom` |
| `rule` | string | `initial`, `thermal`, `low_battery`, `low_power_mode`, `charging_driving`, `driving`, `active_motion`, `stationary`, `default` or `manual` |
| `reason` | string | Human-readable |
| `inputs` | object | A snapshot of every input, each with its own `*_observed_at`, plus `driving_source` (`motion` or `speed`) |

**`diagnostics.connection_test`**: `note`. Sent directly by the connection test, not queued, with `sequence` 0.

## Versioning

- **Internal storage.** The app stores its own Codable representation of each event, frozen at enqueue time. Wire
  changes therefore never alter events that are already queued.
- **Additive changes**, such as new optional fields or new event types, keep `schema_version: 1`.
- **Breaking changes** bump `schema_version` and the `.vN` suffix of `Ce-Type`.

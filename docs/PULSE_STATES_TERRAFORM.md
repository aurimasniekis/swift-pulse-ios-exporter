# Pulse states from the Pulse iOS Exporter (Terraform)

Terraform configuration that turns the events the Pulse iOS Exporter publishes into Pulse **states**: named values that
Pulse keeps up to date from matching events and serves at `/api/v1/states/<name>`. It covers location, motion, device,
network, app/tracking and Health.

> **Requirements and status**
>
> - **Provider:** `aurimasniekis/pulse` **0.1.2** or later from the Terraform registry. It has the `pulse_state`
>   resource and data source, with `set`/`clear`/`value` expressions (expr-lang), up to four sliding `window` blocks,
>   `ttl_seconds`, `backfill` and `change_events`. **Server:** pulsed 0.1.9 or later (written against v0.2.2).
> - **There are no metric objects in Pulse.** Neither the provider nor the server has a metric, time-series or
>   projection object besides states, and the server's Prometheus `/metrics` reports only its own telemetry. Here a
>   "metric" is a **state whose value is a number or an aggregate**: one state per Health metric (a date-keyed reducer)
>   and two states built on sliding `window`s. [What Pulse would need for real
>   metrics](#what-pulse-would-need-for-real-metrics) lists the gaps.
> - **`pulse_state_action`** (provider 0.1.3) is shown separately in
>   [Optional: actions](#optional-actions-provider-013), because 0.1.3 was not yet on the registry when this was written.
>
> **How it was checked (nothing was applied):** `terraform validate` and `terraform plan` passed for all 50 resources
> with provider 0.1.2, so the provider's validators accepted every name, filter, range and window. Every expression
> was also compiled with go-pulse v0.2.2's own `internal/states/expr` package and run against test events: wrong
> types, events from other publishers on the same subject, late events, missing Health keys, a resent day, more than
> 14 days of history and an upper-case zone UUID (sent by early builds). That caught two errors `validate` cannot
> catch, because the provider does not parse expressions: `fromPairs` is refused as a value map, and `all` cannot be a
> variable name. Both are fixed below.

## What it creates

Names start with `var.prefix` (default `iphone`), so they do not collide with other states on the same server.

| State | From | Value (while set) |
|---|---|---|
| `iphone.location` | `location.sample` | lat/lon, accuracy, altitude, speed, course, floor, `event_id`, `occurred_at` |
| `iphone.place` | `location.geocoded` | name, short address, locality, region code, time zone, `for_event_id`, `occurred_at` (of the fix) |
| `iphone.visit` | `location.visit` | set on arrival, cleared on departure; position, `arrived_at`, cached short address |
| `iphone.zone.<key>` (for_each) | `zone.transition` | set inside, cleared outside: `{inside, zone, entered_at}`; initial `{inside:false}` |
| `iphone.zones` | `zone.transition` | map of zone name → `entered_at` for every zone you are inside |
| `iphone.activity` | `motion.activity` | most specific activity, all activities, confidence |
| `iphone.driving` | `motion.activity` | set while `automotive`; `{driving, confidence, occurred_at}` |
| `iphone.steps_today` | `motion.pedometer` | `steps_today`, distance, floors, `day_start` (iPhone only, no Watch) |
| `iphone.battery` | `device.battery`, `device.heartbeat` | level, state, `charging` |
| `iphone.low_power` | `device.power_mode`, `device.heartbeat` | set while Low Power Mode is on |
| `iphone.thermal` | `device.thermal`, `device.heartbeat` | state, `elevated` (serious/critical) |
| `iphone.heartbeat` | `device.heartbeat` | trigger, pending events, collection/upload enabled, app version |
| `iphone.online` | any exporter event | `true`, cleared 1 h after the last event received |
| `iphone.network` | `network.path` | status, `connected`, interfaces, first interface, expensive, constrained |
| `iphone.wifi` | `wifi.current`, `network.path` | SSID; cleared when there is no SSID or no Wi-Fi interface |
| `iphone.app` | `app.lifecycle` | last transition, `last_launch_at`, launch reason, app version/build |
| `iphone.tracking_profile` | `tracking.profile_changed` | profile (`to`), from, mode, rule, reason |
| `iphone.permissions` | `context` of every exporter event | location / accuracy / motion authorisation, `since` |
| `iphone.permission_change` | `permission.changed` | last change: permission, previous, current |
| `iphone.health.<metric>` (for_each, 27) | `health.daily_summary` | newest `date` + `value`, `unit`, `days` (last 14 days with data), `mean_last7` |
| `iphone.health.last_day` | `health.daily_summary` | newest date received, `resent`, key count, `unavailable` |
| `iphone.metrics.rates` | windows | events / event types / location samples in 1 h, speed max/avg 1 h, iPhone steps 24 h |
| `iphone.metrics.battery_24h` | window | battery level min / max / mean over 24 h |

`diagnostics.connection_test` is deliberately not used. It is not queued and has `sequence` 0.

## How the configuration follows the event semantics

1. **One subject, many types.** Every exporter event arrives on one subject (`var.subject`). So each state filters on
   that subject and picks its events in `set`/`clear` with `type` (the `Ce-Type` header, `iosexporter.<type>.v1`) and
   `source == 'pulse-ios-exporter'`. Messages from other publishers on the same subject have neither, so they are ignored. The
   body is `payload` (`payload.data`, `payload.occurred_at`, `payload.context`, `payload.app`).
2. **`occurred_at`, not receive time.** Pulse cannot be told which timestamp to use. `since`, `changed_at`,
   `expires_at`, `ttl_seconds` and windows always use **stream time** (when Pulse stored the event), and `now()` is
   disabled. So every value carries the event's `occurred_at`, and `set`/`clear` include the guard
   `(state.value?.occurred_at ?? '') <= payload.occurred_at`. A late event (visits are reported after departure; an
   offline backlog arrives in a burst) never overwrites a newer value. The comparison is a string comparison, which is
   exact because the exporter always writes UTC RFC 3339 with six fractional digits.
3. **Backfill must be `replay`.** `backfill = "last"` (the default) re-derives a value from *the newest message of each
   subject*. With one shared subject that is a single event, usually of some other type. Every event-driven state
   here therefore uses `backfill = "replay"` over 24 h (frequent types) or 7 days (zones, visits, Health, profile,
   permissions; 7 days is the maximum). A state whose last relevant event is older than that range starts from
   `initial` / `null` until the next event. For example, a zone entered 8 days ago is lost until the next transition,
   and the tracking profile until the next launch (the app sends `tracking.profile_changed` with rule `initial` on
   launch).
4. **Health is per local day.** `health.daily_summary` values belong to `data.date`, not to `occurred_at`. Each metric
   state keeps a `days` map (`date → value`, capped at 14, oldest dropped). The top-level `date`/`value` is the newest
   date seen, so a back-filled older day lands in `days` but does not replace today. A `resent` summary for the same
   date replaces that date's value, because the later event wins. **A missing key means no data:** `set` is false, the
   state does not change, and nothing becomes 0. `mean_last7` is the mean of the last 7 days *that had data* among
   those kept, not of 7 calendar days, and `days_in_mean` says how many.
5. **Health key names are in flux.** The keys come from the regenerated catalog (`HEALTH_DATA.md`,
   `HealthCatalog+Generated.swift`: `step_count`, `resting_heart_rate_avg_per_min`,
   `heart_rate_variability_sdnn_avg_ms`, …). The events currently stored on the live server, from app 0.1.0 build 1,
   still use earlier names (`steps`, `resting_heart_rate_bpm`, `hrv_sdnn_avg_ms`, `active_energy_kcal`,
   `exercise_min`, `stand_min`, `sleeping_wrist_temperature_c`, …). Each entry of `local.health_metrics` lists the
   catalog key first and the old key as a fallback (`m.step_count ?? m.steps`). If the catalog changes again, edit
   only that map.
6. **Geocoding is a separate event.** `iphone.place` follows `location.geocoded` (only results with a `place`) and is
   ordered by `original_occurred_at`. A state cannot read another state, so the correlation happens in the reader: the
   address belongs to the current fix when `iphone.place.for_event_id == iphone.location.event_id`.
7. **Privacy.** Every state is `protected` (the default), so reading needs a token with a `state` grant. States holding
   location, address, Wi-Fi or Health values set `change_events = var.change_events_sensitive` (default `false`).
   With `false`, Pulse does not copy their values into `evt.pulse.state.changed.<name>` events, which any
   `subscribe` grant on that subject could read. The cost is that those states have no history timeline. BSSID and
   full street address are left out on purpose.
8. **Windows use stream time.** The window states count events by the time Pulse received them. An offline backlog
   lands in the window when it arrives, and the trailing edge is late by up to 1/60 of the window. They re-evaluate on
   decay ticks, so they set `change_events = false` to avoid a change event on every tick.

## Configuration

Save the blocks below as one `.tf` file (or split by area). Set the zones you configured in the app; the UUID is
compared case-insensitively:

```hcl
# terraform.tfvars
zones = {
  home = "3f2504e0-4f89-11d3-9a0c-0305e82c3301" # Settings → Geozones → zone → Zone ID
}
```

### Provider, inputs, shared fragments

```hcl
terraform {
  required_version = ">= 1.5"
  required_providers {
    pulse = {
      source  = "aurimasniekis/pulse"
      version = "~> 0.1.2" # pulse_state arrived in 0.1.2
    }
  }
}

# Pulse accepts personal access tokens on its loopback admin listener: run Terraform on the server or through
# `ssh -L 8080:127.0.0.1:8080 <server>`. admin_url/token can also come from PULSE_ADMIN_URL / PULSE_ADMIN_TOKEN(_FILE).
provider "pulse" {
  admin_url  = "http://127.0.0.1:8080"
  token_file = pathexpand("~/.config/pulse/admin.token") # pulse_pat_… with the administrator role
}

# ---------------------------------------------------------------------------------------------------------------------
# Inputs
# ---------------------------------------------------------------------------------------------------------------------

variable "subject" {
  description = "Subject the exporter publishes to (last path segment of the publish URL)."
  type        = string
  default     = "evt.ios.device.telemetry.my-phone"
}

variable "prefix" {
  description = "First token of every state name created here."
  type        = string
  default     = "iphone"
}

variable "zones" {
  description = "Geozones configured in the app: state key => zone_id (Settings → Geozones → zone → Zone ID; compared case-insensitively)."
  type        = map(string)
  default     = {} # e.g. { home = "3F2504E0-4F89-11D3-9A0C-0305E82C3301" }
}

variable "change_events_sensitive" {
  description = "Publish evt.pulse.state.changed.<name> for states that hold location, address, Wi-Fi or health values."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------------------------------------------------
# Shared expression fragments
# ---------------------------------------------------------------------------------------------------------------------

locals {
  # Every exporter event: Ce-Source is pulse-ios-exporter. Other publishers on the same subject are ignored.
  from_app = "source == 'pulse-ios-exporter'"

  # is["<type>"] is true for one exporter event type (Ce-Type iosexporter.<type>.v1).
  is = { for t in [
    "location.sample", "location.visit", "location.geocoded", "zone.transition",
    "motion.activity", "motion.pedometer", "health.daily_summary",
    "device.battery", "device.power_mode", "device.thermal", "device.heartbeat",
    "network.path", "wifi.current", "app.lifecycle", "permission.changed", "tracking.profile_changed",
  ] : t => "(${local.from_app} && type == 'iosexporter.${t}.v1')" }

  # The event is not older than the one the value came from. Exporter timestamps are UTC RFC 3339 with exactly six
  # fractional digits, so string order is time order. Late events (visits, an offline backlog) never overwrite newer ones.
  newer = "(state.value?.occurred_at ?? '') <= payload.occurred_at"

  week = 604800
  day  = 86400
}
```

### Location

Last position, address, the open visit, one state per zone (an at-home style boolean is `iphone.zone.home.active`), and all zones currently inside.

```hcl
resource "pulse_state" "location" {
  name             = "${var.prefix}.location"
  description      = "Last location fix (location.sample), timed by occurred_at."
  filters          = [var.subject]
  set              = "${local.is["location.sample"]} && ${local.newer}"
  value            = <<-EOT
    let d = payload.data;
    {
      'latitude': d.latitude, 'longitude': d.longitude, 'horizontal_accuracy_m': d.horizontal_accuracy_m,
      'altitude_m': d.altitude_m, 'speed_mps': d.speed_mps, 'course_deg': d.course_deg, 'floor': d.floor,
      'trigger': d.trigger, 'event_id': payload.event_id, 'occurred_at': payload.occurred_at
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
  change_events    = var.change_events_sensitive
}

resource "pulse_state" "place" {
  name             = "${var.prefix}.place"
  description      = "Address of the newest geocoded location (location.geocoded), correlated by for_event_id."
  filters          = [var.subject]
  set              = "${local.is["location.geocoded"]} && payload.data?.place != nil && (state.value?.occurred_at ?? '') <= payload.data.original_occurred_at"
  value            = <<-EOT
    let d = payload.data;
    {
      'name': d.place.name, 'short_address': d.place.short_address, 'locality': d.place.locality,
      'region_code': d.place.region_code, 'time_zone': d.place.time_zone,
      'for_event_id': d.original_event_id, 'for_event_type': d.original_event_type,
      'occurred_at': d.original_occurred_at, 'cache_status': d.cache_status
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
  change_events    = var.change_events_sensitive
}

resource "pulse_state" "visit" {
  name             = "${var.prefix}.visit"
  description      = "Set during a CLVisit (arrival without departure yet)."
  filters          = [var.subject]
  set              = "${local.is["location.visit"]} && payload.data.kind == 'arrival' && ${local.newer}"
  clear            = "${local.is["location.visit"]} && payload.data.kind == 'departure' && ${local.newer}"
  value            = <<-EOT
    let d = payload.data;
    {
      'latitude': d.latitude, 'longitude': d.longitude, 'horizontal_accuracy_m': d.horizontal_accuracy_m,
      'arrived_at': d.arrived_at, 'place': d.cached_address?.place?.short_address, 'occurred_at': payload.occurred_at
    }
  EOT
  ttl_seconds      = local.week # a lost departure cannot leave a visit open forever
  backfill         = "replay"
  backfill_seconds = local.week
  change_events    = var.change_events_sensitive
}

# One boolean-style state per configured zone: set inside, cleared outside.
resource "pulse_state" "zone" {
  for_each = var.zones

  name             = "${var.prefix}.zone.${each.key}"
  description      = "Inside geozone ${each.key} (zone.transition)."
  filters          = [var.subject]
  set              = "${local.is["zone.transition"]} && lower(payload.data.zone_id) == '${lower(each.value)}' && payload.data.transition == 'enter' && ${local.newer}"
  clear            = "${local.is["zone.transition"]} && lower(payload.data.zone_id) == '${lower(each.value)}' && payload.data.transition == 'exit' && ${local.newer}"
  value            = "{'inside': true, 'zone': payload.data.zone_name, 'entered_at': payload.occurred_at, 'occurred_at': payload.occurred_at}"
  initial          = jsonencode({ inside = false })
  backfill         = "replay"
  backfill_seconds = local.week
  change_events    = var.change_events_sensitive
}

# Every zone the phone is in, by zone name => entered_at (a map reducer: needs replay to rebuild).
resource "pulse_state" "zones" {
  name             = "${var.prefix}.zones"
  description      = "Zones currently inside, zone_name => entered_at."
  filters          = [var.subject]
  set              = local.is["zone.transition"]
  value            = <<-EOT
    let s = state.value ?? {};
    payload.data.transition == 'enter'
      ? merge(s, {(payload.data.zone_name): payload.occurred_at})
      : omit(s, payload.data.zone_name)
  EOT
  initial          = jsonencode({})
  backfill         = "replay"
  backfill_seconds = local.week
  change_events    = var.change_events_sensitive
}
```

### Motion

Current activity, driving, and today's pedometer totals. `steps_today` is reset by the phone at local midnight; between midnight and the next pedometer event the state still shows yesterday, so compare `day_start`.

```hcl
resource "pulse_state" "activity" {
  name             = "${var.prefix}.activity"
  description      = "Current stabilised motion activity (motion.activity); most specific wins."
  filters          = [var.subject]
  set              = "${local.is["motion.activity"]} && ${local.newer}"
  value            = <<-EOT
    let a = payload.data.activities;
    {
      'activity': 'automotive' in a ? 'automotive' : 'cycling' in a ? 'cycling' : 'running' in a ? 'running'
                : 'walking' in a ? 'walking' : 'stationary' in a ? 'stationary' : 'unknown',
      'activities': a, 'confidence': payload.data.confidence, 'occurred_at': payload.occurred_at
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
}

resource "pulse_state" "driving" {
  name             = "${var.prefix}.driving"
  description      = "Motion activity says automotive."
  filters          = [var.subject]
  set              = "${local.is["motion.activity"]} && 'automotive' in payload.data.activities && ${local.newer}"
  clear            = "${local.is["motion.activity"]} && !('automotive' in payload.data.activities) && ${local.newer}"
  value            = "state.active ? state.value : {'driving': true, 'confidence': payload.data.confidence, 'occurred_at': payload.occurred_at}"
  initial          = jsonencode({ driving = false })
  ttl_seconds      = 21600
  backfill         = "replay"
  backfill_seconds = local.day
}

resource "pulse_state" "steps_today" {
  name             = "${var.prefix}.steps_today"
  description      = "iPhone pedometer totals since local midnight (motion.pedometer steps_today etc.)."
  filters          = [var.subject]
  set              = "${local.is["motion.pedometer"]} && payload.data?.steps_today != nil && ${local.newer}"
  value            = <<-EOT
    let d = payload.data;
    {
      'steps': d.steps_today, 'distance_m': d.distance_today_m,
      'floors_ascended': d.floors_ascended_today, 'floors_descended': d.floors_descended_today,
      'day_start': d.day_start, 'occurred_at': payload.occurred_at
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
}
```

### Device

Battery, Low Power Mode, thermal state, last heartbeat and online. `device.heartbeat` fills in battery, power mode and thermal state between dedicated events. The `newer` guard keeps the most recent observation, whichever event type it came from. `iphone.online` keeps a constant value, so each event only renews its TTL; a `clear` (no event for 1 h) is the offline signal.

```hcl
resource "pulse_state" "battery" {
  name             = "${var.prefix}.battery"
  description      = "Battery level and charge state (device.battery, device.heartbeat)."
  filters          = [var.subject]
  set              = "(${local.is["device.battery"]} || (${local.is["device.heartbeat"]} && payload.data?.battery_state != nil)) && ${local.newer}"
  value            = <<-EOT
    let b = type == 'iosexporter.device.battery.v1';
    let st = b ? payload.data.state : payload.data.battery_state;
    {
      'level_percent': b ? payload.data.level_percent : payload.data.battery_level_percent,
      'state': st, 'charging': st in ['charging', 'full'], 'occurred_at': payload.occurred_at
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
}

resource "pulse_state" "low_power" {
  name             = "${var.prefix}.low_power"
  description      = "Low Power Mode is on (device.power_mode, device.heartbeat)."
  filters          = [var.subject]
  set              = "(${local.is["device.power_mode"]} || ${local.is["device.heartbeat"]}) && payload.data?.low_power_mode_enabled == true && ${local.newer}"
  clear            = "(${local.is["device.power_mode"]} || ${local.is["device.heartbeat"]}) && payload.data?.low_power_mode_enabled == false && ${local.newer}"
  value            = "state.active ? state.value : {'enabled': true, 'occurred_at': payload.occurred_at}"
  initial          = jsonencode({ enabled = false })
  backfill         = "replay"
  backfill_seconds = local.day
}

resource "pulse_state" "thermal" {
  name             = "${var.prefix}.thermal"
  description      = "Thermal state (device.thermal, device.heartbeat)."
  filters          = [var.subject]
  set              = "(${local.is["device.thermal"]} || (${local.is["device.heartbeat"]} && payload.data?.thermal_state != nil)) && ${local.newer}"
  value            = <<-EOT
    let s = type == 'iosexporter.device.thermal.v1' ? payload.data.state : payload.data.thermal_state;
    {'state': s, 'elevated': s in ['serious', 'critical'], 'occurred_at': payload.occurred_at}
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
}

resource "pulse_state" "heartbeat" {
  name             = "${var.prefix}.heartbeat"
  description      = "Last device.heartbeat."
  filters          = [var.subject]
  set              = "${local.is["device.heartbeat"]} && ${local.newer}"
  value            = <<-EOT
    let d = payload.data;
    {
      'trigger': d.trigger, 'pending_events': d.pending_events, 'network_status': d.network_status,
      'collection_enabled': d.collection_enabled, 'upload_enabled': d.upload_enabled,
      'app_version': payload.app?.version, 'occurred_at': payload.occurred_at
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
}

# Online = Pulse received any exporter event in the last hour (stream time: delivery, not observation).
resource "pulse_state" "online" {
  name             = "${var.prefix}.online"
  description      = "An exporter event arrived within the last hour."
  filters          = [var.subject]
  set              = local.from_app
  value            = "true"
  initial          = jsonencode(false)
  ttl_seconds      = 3600
  backfill         = "replay"
  backfill_seconds = 3600
}
```

### Network

`network.path` is a routing hint, not reachability. `wifi.current` needs the Wi-Fi entitlement; without it the Wi-Fi state stays at `initial`.

```hcl
resource "pulse_state" "network" {
  name             = "${var.prefix}.network"
  description      = "Network path (network.path). A routing hint, not proof of reachability."
  filters          = [var.subject]
  set              = "${local.is["network.path"]} && ${local.newer}"
  value            = <<-EOT
    let d = payload.data;
    {
      'status': d.status, 'connected': d.status == 'satisfied', 'interfaces': d.interfaces,
      'interface': first(d.interfaces), 'expensive': d.is_expensive, 'constrained': d.is_constrained,
      'occurred_at': payload.occurred_at
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
}

resource "pulse_state" "wifi" {
  name             = "${var.prefix}.wifi"
  description      = "Joined Wi-Fi SSID (wifi.current); cleared when no SSID or the path has no Wi-Fi interface."
  filters          = [var.subject]
  set              = "${local.is["wifi.current"]} && payload.data?.ssid != nil && ${local.newer}"
  clear            = "((${local.is["wifi.current"]} && payload.data?.ssid == nil) || (${local.is["network.path"]} && !('wifi' in payload.data.interfaces))) && ${local.newer}"
  value            = "{'ssid': payload.data.ssid, 'occurred_at': payload.occurred_at}"
  initial          = jsonencode({ ssid = null })
  backfill         = "replay"
  backfill_seconds = local.day
  change_events    = var.change_events_sensitive
}
```

### App and tracking

The last lifecycle transition (keeping the last launch), the tracking profile, and permissions. `iphone.permissions` reads the `context` that every event carries, so it backfills quickly. Its value changes (and gets a new `since`) only when a permission actually changes. `iphone.permission_change` keeps the last explicit `permission.changed`.

```hcl
resource "pulse_state" "app" {
  name             = "${var.prefix}.app"
  description      = "Last app.lifecycle transition and the last launch."
  filters          = [var.subject]
  set              = "${local.is["app.lifecycle"]} && ${local.newer}"
  value            = <<-EOT
    let d = payload.data;
    let launch = d.transition == 'launch';
    {
      'transition': d.transition, 'app_state': payload.context?.app_state,
      'last_launch_at': launch ? payload.occurred_at : state.value?.last_launch_at,
      'launch_reason': launch ? d.launch_reason : state.value?.launch_reason,
      'launched_in_background': launch ? d.launched_in_background : state.value?.launched_in_background,
      'version': payload.app?.version, 'build': payload.app?.build, 'occurred_at': payload.occurred_at
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.week
}

resource "pulse_state" "tracking_profile" {
  name             = "${var.prefix}.tracking_profile"
  description      = "Active tracking profile (tracking.profile_changed)."
  filters          = [var.subject]
  set              = "${local.is["tracking.profile_changed"]} && ${local.newer}"
  value            = <<-EOT
    let d = payload.data;
    {'profile': d.to, 'from': d.from, 'mode': d.mode, 'rule': d.rule, 'reason': d.reason, 'occurred_at': payload.occurred_at}
  EOT
  backfill         = "replay"
  backfill_seconds = local.week
}

# Current permissions from the context every exporter event carries; changes only when a permission changes.
resource "pulse_state" "permissions" {
  name             = "${var.prefix}.permissions"
  description      = "Location / accuracy / motion authorisation (event context)."
  filters          = [var.subject]
  set              = "${local.from_app} && payload?.context != nil && (state.value?.since ?? '') <= payload.occurred_at"
  value            = <<-EOT
    let c = payload.context;
    let p = state.value ?? {};
    let n = {'location': c.location_authorization, 'location_accuracy': c.location_accuracy, 'motion': c.motion_authorization};
    p.location == n.location && p.location_accuracy == n.location_accuracy && p.motion == n.motion
      ? p : merge(n, {'since': payload.occurred_at})
  EOT
  backfill         = "replay"
  backfill_seconds = local.day
}

resource "pulse_state" "permission_change" {
  name             = "${var.prefix}.permission_change"
  description      = "Last permission.changed event."
  filters          = [var.subject]
  set              = "${local.is["permission.changed"]} && ${local.newer}"
  value            = "{'permission': payload.data.permission, 'previous': payload.data.previous, 'current': payload.data.current, 'occurred_at': payload.occurred_at}"
  backfill         = "replay"
  backfill_seconds = local.week
}
```

### Health

One state per metric via `for_each` over `local.health_metrics`. Add or remove rows freely: each row is one state (up to 4096 states by default, `PULSE_STATES_MAX`). Keys follow [HEALTH_DATA.md](HEALTH_DATA.md): summed types are `<name>_<unit>`, readings use `_avg_`/`_min_`/`_max_`. The averages are used here.

```hcl
locals {
  # name => metric keys to try in order (current catalog key first, then keys sent by app 0.1.0 build 1) and unit.
  health_metrics = {
    steps              = { keys = ["step_count", "steps"], unit = "count" }
    distance_walk_run  = { keys = ["distance_walking_running_m"], unit = "m" }
    active_energy      = { keys = ["active_energy_burned_kcal", "active_energy_kcal"], unit = "kcal" }
    resting_energy     = { keys = ["basal_energy_burned_kcal", "resting_energy_kcal"], unit = "kcal" }
    exercise           = { keys = ["apple_exercise_time_min", "exercise_min"], unit = "min" }
    stand              = { keys = ["apple_stand_time_min", "stand_min"], unit = "min" }
    flights_climbed    = { keys = ["flights_climbed"], unit = "count" }
    resting_heart_rate = { keys = ["resting_heart_rate_avg_per_min", "resting_heart_rate_bpm"], unit = "bpm" }
    heart_rate_avg     = { keys = ["heart_rate_avg_per_min", "heart_rate_avg_bpm"], unit = "bpm" }
    walking_heart_rate = { keys = ["walking_heart_rate_average_avg_per_min", "walking_heart_rate_avg_bpm"], unit = "bpm" }
    hrv_sdnn           = { keys = ["heart_rate_variability_sdnn_avg_ms", "hrv_sdnn_avg_ms"], unit = "ms" }
    respiratory_rate   = { keys = ["respiratory_rate_avg_per_min", "respiratory_rate_avg_brpm"], unit = "breaths/min" }
    oxygen_saturation  = { keys = ["oxygen_saturation_avg_pct"], unit = "%" }
    vo2_max            = { keys = ["vo2_max_avg_ml_kg_min"], unit = "ml/kg/min" }
    sleep_asleep       = { keys = ["sleep_asleep_min"], unit = "min" }
    sleep_in_bed       = { keys = ["sleep_in_bed_min"], unit = "min" }
    sleep_deep         = { keys = ["sleep_deep_min"], unit = "min" }
    sleep_rem          = { keys = ["sleep_rem_min"], unit = "min" }
    sleep_core         = { keys = ["sleep_core_min"], unit = "min" }
    sleep_awake        = { keys = ["sleep_awake_min"], unit = "min" }
    wrist_temperature  = { keys = ["apple_sleeping_wrist_temperature_avg_c", "sleeping_wrist_temperature_c"], unit = "degC" }
    walking_speed      = { keys = ["walking_speed_avg_m_s"], unit = "m/s" }
    body_mass          = { keys = ["body_mass_avg_kg"], unit = "kg" }
    time_in_daylight   = { keys = ["time_in_daylight_min"], unit = "min" }
    mindful            = { keys = ["mindful_session_duration_min"], unit = "min" }
    workouts           = { keys = ["workouts_count"], unit = "count" }
    workouts_duration  = { keys = ["workouts_duration_min"], unit = "min" }
  }

  # "m.k1 ?? m.k2": the first key the summary has. Missing keys stay nil (no data), never 0.
  health_pick     = { for k, v in local.health_metrics : k => join(" ?? ", [for key in v.keys : "m.${key}"]) }
  health_pick_raw = { for k, v in local.health_metrics : k => join(" ?? ", [for key in v.keys : "payload.data?.metrics?.${key}"]) }
}

# One state per metric: the newest day's value, the last 14 days that had data, and their last-7 mean.
resource "pulse_state" "health" {
  for_each = local.health_metrics

  name             = "${var.prefix}.health.${each.key}"
  description      = "HealthKit ${each.key} per local day (health.daily_summary; ${join(", ", each.value.keys)})."
  filters          = [var.subject]
  set              = "${local.is["health.daily_summary"]} && (${local.health_pick_raw[each.key]}) != nil"
  value            = <<-EOT
    let m = payload.data.metrics;
    let v = ${local.health_pick[each.key]};
    let date = payload.data.date;
    let p = state.value ?? {};
    let merged = merge(p.days ?? {}, {(date): v});
    let days = len(merged) > 14 ? omit(merged, first(keys(merged))) : merged;
    let vals = map(toPairs(days), #[1]);
    let last7 = vals[len(vals) > 7 ? len(vals) - 7 : 0:];
    let newest = date >= (p.date ?? '');
    {
      'date': newest ? date : p.date, 'value': newest ? v : p.value, 'unit': '${each.value.unit}',
      'days': days, 'mean_last7': mean(last7), 'days_in_mean': len(last7)
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.week
  change_events    = var.change_events_sensitive
}

resource "pulse_state" "health_last_day" {
  name             = "${var.prefix}.health.last_day"
  description      = "Newest health.daily_summary day received."
  filters          = [var.subject]
  set              = "${local.is["health.daily_summary"]} && (state.value?.date ?? '') <= payload.data.date"
  value            = <<-EOT
    let d = payload.data;
    {
      'date': d.date, 'time_zone': d.time_zone, 'resent': d.resent ?? false,
      'metrics': len(d.metrics ?? {}), 'requested': len(d.requested ?? []), 'unavailable': d.unavailable?.metrics
    }
  EOT
  backfill         = "replay"
  backfill_seconds = local.week
}
```

### Metrics (sliding windows)

These aggregate over Pulse's receive time and decay on their own without events. Empty aggregates are `null`, not 0 (`min`/`max`/`avg` of an empty window are `null`, and `iphone_steps_24h` is `null` without pedometer data).

```hcl
resource "pulse_state" "rates" {
  name          = "${var.prefix}.metrics.rates"
  description   = "Rolling counts and sums over received exporter events."
  filters       = [var.subject]
  change_events = false # windows change on every decay tick

  window {
    name             = "events_1h"
    duration_seconds = 3600
    where            = local.from_app
    key              = "type"
  }
  window {
    name             = "locations_1h"
    duration_seconds = 3600
    where            = local.is["location.sample"]
  }
  window {
    name             = "speed_1h"
    duration_seconds = 3600
    where            = "${local.is["location.sample"]} && (payload.data?.speed_mps ?? -1) >= 0"
    value            = "payload.data.speed_mps"
  }
  window {
    name             = "steps_24h"
    duration_seconds = local.day
    where            = "${local.is["motion.pedometer"]} && payload.data?.steps != nil"
    value            = "payload.data.steps"
  }

  value   = <<-EOT
    {
      'events_1h': window.events_1h.count, 'event_types_1h': window.events_1h.distinct,
      'location_samples_1h': window.locations_1h.count,
      'max_speed_mps_1h': window.speed_1h.max, 'avg_speed_mps_1h': window.speed_1h.avg,
      'iphone_steps_24h': window.steps_24h.count > 0 ? window.steps_24h.sum : nil,
      'partial': window.events_1h.partial || window.steps_24h.partial
    }
  EOT
  initial = jsonencode(null)
}

resource "pulse_state" "battery_24h" {
  name          = "${var.prefix}.metrics.battery_24h"
  description   = "Battery level min / max / mean over the last 24 h of reports."
  filters       = [var.subject]
  change_events = false

  window {
    name             = "level"
    duration_seconds = local.day
    where            = "(${local.is["device.battery"]} && payload.data?.level_percent != nil) || (${local.is["device.heartbeat"]} && payload.data?.battery_level_percent != nil)"
    value            = "type == 'iosexporter.device.battery.v1' ? payload.data.level_percent : payload.data.battery_level_percent"
  }

  value = "{'min': window.level.min, 'max': window.level.max, 'mean': window.level.avg, 'reports': window.level.count, 'partial': window.level.partial}"
}
```

### Reading the states

A token limited to these states. Then `curl -H "Authorization: Bearer $TOKEN" https://<pulse host>/api/v1/states/iphone.battery` returns the document (`active`, `value`, `since`, `changed_at`, `expires_at`), and `/api/v1/states/iphone.battery/value` returns only the value. A valid token without a matching grant gets 404.

```hcl
# A token that may read these states (GET /api/v1/states/<name> and /value), nothing else.
resource "pulse_http_token" "iphone_states_reader" {
  name            = "${var.prefix}-states-reader"
  description     = "Reads ${var.prefix}.* states"
  grants          = [{ action = "state", subject = "${var.prefix}.>" }]
  expires_in_days = 365
}

output "iphone_states_reader_token" {
  value     = pulse_http_token.iphone_states_reader.secret
  sensitive = true
}

output "read_paths" {
  value = merge(
    { for k, s in pulse_state.health : s.name => s.read_path },
    { for k, s in pulse_state.zone : s.name => s.read_path },
  )
}
```

## Optional: actions (provider 0.1.3)

`pulse_state_action` (an outbound webhook or alert when a state is set, cleared or changes, or has held its value) is
in provider **v0.1.3** (docs at tag `v0.1.3`, `docs/resources/state_action.md`). This block was **not** run through
`terraform validate`, because 0.1.3 was not on the registry when it was written. The two `condition` expressions were compiled with the server's compiler (kind `condition`).

```hcl
# Needs: version = "~> 0.1.3" and pulsed >= 0.2.0. Token: states.write + alerts.write.
resource "pulse_state_action" "phone_offline" {
  state_id         = pulse_state.online.id
  name             = "phone-offline"
  trigger          = "clear" # no exporter event for 1 h
  target           = "alert"
  severity         = "warning"
  include_value    = false
  cooldown_seconds = 21600
}

resource "pulse_state_action" "battery_low" {
  state_id         = pulse_state.battery.id
  name             = "battery-low"
  trigger          = "change"
  condition        = "(state.value?.level_percent ?? 100) <= 15 && (prev.value?.level_percent ?? 100) > 15 && !state.value.charging"
  target           = "alert"
  severity         = "info"
  cooldown_seconds = 3600
}
```

## What Pulse would need for real metrics

None of the items below exists in provider 0.1.2/0.1.3 or in pulsed v0.2.2. They are listed instead of guessing
at HCL:

- **A metric or time-series object.** States hold one current value (at most 4 KiB). History is only the change-event
  timeline, and only with `change_events = true`. There is no way to store or query a numeric series such as daily
  steps over months; the 14-day `days` map is a workaround.
- **Event-time semantics.** A choice of timestamp (for example a JSON path such as `payload.occurred_at`, or
  `ce_time`) for `since`/`changed_at`, TTL and window buckets. Today all of them use stream time, and `now()` and
  date parsing are disabled.
- **Calendar or keyed aggregation.** Windows are sliding (60 s to 7 d) over stream time. There are no per-day buckets
  keyed by a payload field (needed for Health `date`) and no "latest per key" with replacement.
- **Type-aware backfill.** `backfill = "last"` is per subject. A "last matching event", or a replay longer than 7
  days, would let low-rate types (zones, profile) rebuild correctly from one shared subject.
- **Prometheus export of state values** (`pulse_state_value{name=…}`), which the design deliberately excludes (no
  state names in labels).

Splitting the exporter's events onto per-type subjects (for example `evt.ios.my-phone.<type>`) would make
`backfill = "last"` work. That needs one publish URL per type, and the app sends everything to one configured URL.

## Sources

- Terraform registry, provider [`aurimasniekis/pulse`](https://registry.terraform.io/providers/aurimasniekis/pulse/latest/docs):
  `pulse_state` resource and data source, `http_token`, `alert_rule`.
- [`aurimasniekis/terraform-provider-pulse`](https://github.com/aurimasniekis/terraform-provider-pulse): tags v0.1.2
  (`internal/provider/resource_state.go`, `docs/resources/http_token.md`) and v0.1.3 (`CHANGELOG.md`,
  `docs/resources/state_action.md`).
- [`aurimasniekis/go-pulse`](https://github.com/aurimasniekis/go-pulse) v0.2.2: `docs/design/states.md` (definition and
  semantics, expression sandbox, backfill, windows, read API, Terraform), `internal/states/expr`,
  `docs/operator/configuration.md` (`PULSE_STATES_*`), `CHANGELOG.md`.
- This repository: [EVENT_SCHEMA.md](EVENT_SCHEMA.md), [HEALTH_DATA.md](HEALTH_DATA.md),
  [PULSE_INTEGRATION.md](PULSE_INTEGRATION.md), and `Payloads.swift` / `HealthCatalog+Generated.swift` in the core
  package. `zone_id` is sent lowercase; very early builds sent it upper-case, hence the case-insensitive comparison.

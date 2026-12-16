# Background execution and capabilities

iOS decides when this app runs. This document lists the public mechanisms the app uses and what each one actually
guarantees. Development used an iPhone 15 Pro Max and the iPhone and iPad simulators; behaviour noted as observed on
the device is marked as such. Long-term background behaviour depends on the device, its usage and the iOS version, so
check it yourself with [DEVICE_TEST_PLAN.md](DEVICE_TEST_PLAN.md).

## Mechanisms used

| Mechanism | Needs | Gives | Limits |
|---|---|---|---|
| Standard location updates in background (`allowsBackgroundLocationUpdates`, `UIBackgroundModes: location`) | "Always" + background collection on | Continuous fixes while moving; app keeps running | Battery cost. Auto-pause (when enabled) may stop updates when stationary; iOS can still suspend after long stillness. Blue indicator if enabled |
| `CLBackgroundActivitySession` | Started in foreground; only while "Show location indicator" is on | Makes continuous background collection explicit to the system | Always shows the blue location pill; ends if the app is terminated. Not required with "Always" access |
| `CLServiceSession` | — | Declares required authorization (`whenInUse`/`always`) for the feature | Does not grant permission |
| Significant-change monitoring | "Always" | Wakes or **relaunches** the app after ~500 m+ movement (cell/Wi-Fi based) | Coarse; typically minutes apart; no relaunch after the user force-quits |
| Visit monitoring | "Always" | Arrival/departure at places; relaunches the app | Delivered late (often after departure); coarse |
| `CLMonitor` geozones | "Always" for background | Entry/exit; relaunches the app | ≤ 20 conditions; ~100 m minimum useful radius; events can be delayed minutes or fire outside the boundary |
| `BGAppRefreshTask` | Background App Refresh on | Opportunistic short run (heartbeat, drain) | iOS schedules based on usage; may never run; not in Low Power Mode |
| `BGProcessingTask` | network | Longer drain of a backlog | Usually overnight while charging |
| `beginBackgroundTask` | — | ~30 s to finish an in-flight request after backgrounding or a wake | On expiry the request is cancelled; the event stays queued |

**Deliberately not used:**

- silent push notifications (no server-side component),
- a background `URLSession` (ordered one-at-a-time delivery needs the app to pick the next event anyway),
- audio or VoIP background modes (not legitimate for this purpose),
- CarPlay or Bluetooth car detection (requires entitlements, or is private).

## Geozones: two sources

`CLMonitor` is what wakes or relaunches a suspended app at a zone boundary, but it is a low-power service and can be
late. On the development iPhone, an exit was reported about 26 minutes after the app's own GPS fixes were already
kilometres away. So the app also judges zones from every location fix it receives (`ZoneFixClassifier`, core, unit-tested):

- **Inside** when the fix's whole accuracy circle is inside the zone (`distance + accuracy ≤ radius`).
- **Outside** when the whole circle is beyond the zone plus a margin (`distance − accuracy ≥ radius + max(25 m, 10 % of
  radius)`), so a fix hovering on the boundary does not flap.
- Fixes worse than 100 m, or anything in between, decide nothing.

Zones can be created anywhere, including places not visited yet. A new or moved zone starts in the `unknown` state:
its first determination (from a fix or the monitor) is recorded as a baseline without an event, and every crossing
after that is reported.

Each crossing is reported once, from whichever source sees it first; `zone.transition.detected_by` says which. A monitor
report that contradicts a clear fix from the last 2 minutes is ignored, and so is one older than the state already
recorded. When the app is suspended with no location updates, only the monitor can notice a crossing, so its delay
still applies then.

## What this means in practice

- **App in the foreground:** everything works and updates are immediate.
- **Background collection on with "Always" permission:**
  - In the balanced, driving or high-accuracy profiles, location keeps flowing and delivery continues while the app
    runs.
  - In the low-power profile, standard updates stop in the background. The app sleeps until a significant change,
    visit or zone event wakes it, then records, delivers for up to ~30 s, and sleeps again.
- **After a force-quit:** nothing runs until the user opens the app again. This is an iOS policy.
- **After a reboot, before the first unlock:**
  - The database and Keychain are locked.
  - Wakes can still deliver locations. They are buffered in memory (up to 1,000) and written once the device is
    unlocked.
  - If iOS terminates the app before then, those buffered events are lost. The loss is counted when it is observable.
- **Heartbeats** are recorded only when the app is already running. A gap in heartbeats means iOS kept the app
  suspended. The app never back-fills gaps.

## Adaptive mode

The adaptive engine (`AdaptiveProfileEngine`, pure and unit-tested) picks a profile from charging state, battery
level, Low Power Mode, thermal state, motion activity, location speed and dwell. Rules are listed by precedence:

1. Thermal state serious or critical → **Low power** (immediate).
2. Battery ≤ 20 % or Low Power Mode, while not charging → **Low power** (immediate).
3. Charging or full **and** driving → **High accuracy** (best accuracy, 10 m filter, automotive navigation, no
   auto-pause).
4. Driving → **Driving balanced** (10 m accuracy, 25 m filter).
5. Walking, running or cycling → **Balanced**.
6. Stationary for ≥ 5 min, or an open visit → **Low power**.
7. Otherwise → **Balanced**.

"Driving" means Core Motion `automotive` with medium or high confidence. Without motion data (no permission, or an
iPad without the coprocessor), speed of at least 7 m/s sustained for 60 s with a good speed accuracy counts as
driving; such changes are labeled "inferred from speed".

**Hysteresis:**

- Upgrades wait 30 s.
- Downgrades wait 2 min; leaving a driving profile waits 3 min, which absorbs traffic lights.
- A profile changes at most once a minute, except for the immediate safety rules.

Every change records `tracking.profile_changed` with the rule and an input snapshot.

**Honest limits.**

- Inputs only change while the app runs.
- In the low-power profile, a drive is noticed at the next significant-change or visit wake. That is typically a few
  hundred metres to a few kilometres, or several minutes, after departure. On each wake the app asks Core Motion for
  the last 10 minutes of activity, so it can upgrade at once.
- The fixed presets exist for users who prefer predictable behavior.

## Capability matrix

Settings → Permissions and capabilities shows each capability in one of these states:

| State | Meaning |
|---|---|
| Enabled | Working |
| Available, off | Can be turned on in the app |
| Permission not requested | The app has not asked yet |
| Permission denied | The user said no; change it in Settings |
| Restricted | Blocked by Screen Time or a device profile |
| Temporarily unavailable | For example, approximate location only, or no battery level in the Simulator |
| Not supported | The hardware or OS does not offer it |

## iPad notes

- **Location on Wi-Fi-only iPads:** location is Wi-Fi based and coarse, and significant-change monitoring can be
  unavailable.
- **Motion:** many iPads have no motion coprocessor. Motion and pedometer show "Not supported", and adaptive mode uses
  the speed fallback instead.
- **Layout:** the tab bar becomes a sidebar.

## Background location indicator (blue arrow / pill)

With "Always" access the app asks iOS not to show the background location indicator unless **Show location
indicator in background** is on. Two things can still keep it visible:

- A `CLBackgroundActivitySession` always shows the indicator, and an active one survives app termination (tapping
  the indicator relaunches the app). The app creates one only while the indicator setting is on.
- Location state from earlier runs can outlive the app. On an iPhone 15 Pro Max with iOS 27.2.1, an indicator left
  over from earlier development builds stayed after the app was killed and after collection was turned off. Setting
  the app's location access to Never removed it, but it came back when access was set to Always again. A phone
  restart cleared it for good. The geozone monitor (`CLMonitor`), also persistent iOS state, is now opened only
  while zones are being monitored.

If the indicator stays after turning the setting off: restart the phone.

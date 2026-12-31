# Physical device test plan

The Simulator cannot reproduce background execution, motion hardware, significant-change relaunches, visits, real geozone
behaviour, Wi-Fi information or protected-data locking. Run these on real hardware before relying on the app.
Record device model, iOS version, preset and outcome for each.

| # | Scenario | Steps | Expected |
|---|---|---|---|
| 1 | First run | Install, complete onboarding, enable collection | Only "When In Use" is requested; no motion prompt |
| 2 | Background collection | Enable background collection, grant Always, preset Balanced, lock phone, walk 1 km | Samples recorded while locked; blue indicator if enabled; delivered in order |
| 3 | Low power wakes | Preset Low power, background on, travel > 2 km with app suspended | Significant-change samples appear (coarse, delayed); `trigger: significant_change` |
| 4 | Relaunch after termination | Background on; let iOS terminate the app (do **not** force-quit); travel | App relaunches; `app.lifecycle` with `launched_in_background: true` |
| 5 | Force-quit | Force-quit, travel | Nothing recorded until the app is opened (documented iOS behaviour) |
| 6 | Visits | Stay at a place 20+ min, leave | `location.visit` arrival/departure, possibly delayed |
| 7 | Geozones | Create a 200 m zone at a place you leave; leave and return with the app suspended | `zone.transition` exit and enter (`detected_by: monitor`), possibly minutes late; no transition on creation |
| 8 | Zone limit | Create 21 zones | 21st shown "limit reached", not registered |
| 9 | Adaptive: charging + driving | Adaptive preset, motion enabled, drive while charging | `tracking.profile_changed` to `high_accuracy`, rule `charging_driving` |
| 10 | Adaptive: stop at lights | While driving, stop < 3 min | Profile stays driving |
| 11 | Adaptive: thermal/battery | Low Power Mode on while unplugged | Immediate change to `low_power` |
| 12 | iPad without motion | Adaptive on an iPad without M-coprocessor | Motion "Not supported"; driving inferred from speed |
| 13 | Offline backlog | Airplane mode 1 h while moving, then reconnect | Events queue; delivered oldest-first; one geocoding lookup for the latest point only |
| 14 | Locked after reboot | Reboot, do not unlock, move (Always) | No crash; events buffered; after unlock they are stored; loss (if any) counted |
| 15 | Bad credential | Enter wrong token | Exactly one 401; delivery blocked; no automatic retries |
| 16 | Endpoint change | Queue events, change URL | Events not sent to new URL until "Send to current endpoint" |
| 17 | Wi-Fi info | Build with `PULSE_WIFI_INFO = YES`, enable the toggle | `wifi.current` with SSID when joined |
| 18 | Background refresh | Leave overnight with backlog | Some `device.heartbeat` with `trigger: background_refresh` (not guaranteed) |
| 19 | Disk/queue limit | Set max events low, collect | New events refused and counted; queue untouched |
| 20 | Barometer | Enable Settings → Sensors and events → Barometer, walk up two floors | Location samples carry `barometer` with pressure and `relative_altitude_m` ≈ +6 m |
| 21 | Zone placed ahead | Before going somewhere, create a zone there by tapping the map (or searching); then go there | No event when it is created; `zone.transition` enter on arrival |
| 22 | Zones from fixes | With background collection on, drive out of a zone and back | Exit and enter from the first clear fix (`detected_by: location`, with `distance_m`); no second event when `CLMonitor` reports the same crossing later |
| 23 | Nearby places | Enable reverse geocoding with Nearby places; stand still outdoors with a precise fix | `location.geocoded` with `place.nearby_places`, closest first, at most 10; none for fixes worse than 50 m |
| 24 | Health summary | Enable Daily Health summary, grant access to a few types, wait for the next day (or use "Send the last 7 days again") | One `health.daily_summary` per finished day with the selected keys; `resent: true` on re-sent days |
| 25 | Health denied | Deny Health access for some types | Summary omits them; no error and no zeros (HealthKit never reveals denial) |
| 26 | Delete all data | Settings → Storage and data → Delete all local data | Queue, log, counters, cache, zones cleared |

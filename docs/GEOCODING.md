# Reverse geocoding

Reverse geocoding is optional and off by default. Turning it on shows an explanation first: coordinates are sent to
Apple's mapping service.

## Provider

The app uses iOS 26 `MKReverseGeocodingRequest`. It does not use `CLGeocoder` or `MKPlacemark`, which are deprecated
in iOS 26. MapKit 26 exposes these fields, and the app records only these:

| Field | Source |
|---|---|
| `name` | `MKMapItem.name` |
| `full_address`, `short_address` | `MKMapItem.address` |
| `locality`, `locality_with_context`, `region`, `region_code` | `MKMapItem.addressRepresentations` |
| `time_zone` | `MKMapItem.timeZone` |

Street, house number, postal code and sub-locality are not separate fields in this API, so they are never invented or
parsed out of the formatted address. Partial results keep whichever fields exist. Empty results produce an event with
no `place` and `result_count: 0`.

## Nearby places

With **Nearby places** on (Settings → Reverse geocoding → Places, on by default once geocoding is enabled), each
lookup also runs an `MKLocalPointsOfInterestRequest` around the fix: shops, cafés, transit stops, parks and so on. The
closest ones (10 by default, 1–25) are added to the event as `place.nearby_places`, sorted by distance from the
event's coordinate. Each entry carries its own coordinate and distance.

- **Only for precise fixes.** A list of "nearby" places means little for a fuzzy fix, so it is looked up only when
  the fix is 50 m or better. Otherwise `nearby_places` is absent.
- **Candidates, not a check-in.** Being 18 m from a café does not mean you are in it. The app reports what is
  nearby and how far; deciding where you were is up to the consumer.
- **Same request budget.** It runs under the same thresholds, throttling, offline handling and cache as the address
  lookup. If it fails, the address is still published, `nearby_places` is absent and the error shows under geocoding
  status. A later fix in the same place tries again.
- **Cache.** Up to 25 of the closest places are cached with the address. A cache hit re-sorts them by distance from
  the new fix before taking the closest 10. Entries cached before this feature existed are refreshed the first time a
  qualifying fix needs them. Cached addresses attached to `location.sample` (`cached_address`) never carry the list.
- **Categories** are MapKit's `MKPointOfInterestCategory` in snake_case (`MKPOICategoryEVCharger` → `ev_charger`).

`location.geocoded` also lists `zones`: the names of your geozones that clearly contain the fix.

## When a lookup happens

`GeocodingCoordinator` (core, unit-tested) runs a lookup only when all of these hold:

- geocoding is enabled and the privacy notice was acknowledged;
- the location event is already **persisted**, so recording never waits for geocoding;
- the fix accuracy is ≤ 100 m (configurable);
- at least 5 min have passed **and** the device has moved at least 250 m since the last lookup (both configurable);
- the network path is satisfied;
- the upload backlog is ≤ 25 events, so uploads come first.

Only one lookup is in flight at a time. While waiting, a newer candidate *replaces* the pending one, so being offline
for hours produces a single lookup for the latest point on reconnect and never a backlog of historical lookups.

**Failure handling:**

| Failure | Handling |
|---|---|
| MapKit throttling (`MKError.loadingThrottled`) | Back off 60 s, doubling up to 30 min |
| Offline | Wait for a network path |
| Other errors | Counted and shown under geocoding status; not retried and never treated as an upload error |

## Events and provenance

- **Location events are never mutated.** The result is a new `location.geocoded` event with its own id. It carries
  `original_event_id`, `original_occurred_at`, the source coordinate and accuracy, `completed_at`, provider, locale and
  cache status. Its `occurred_at` is the completion time.
- **Cached addresses on location events.** When a cached result exists within 25 m of a new fix, the location sample
  carries it inline as `cached_address`, with:
  - `source: "cache"`
  - `fetched_at` and `age_s`
  - the **original** geocoded coordinate
  - `distance_m` from the new fix

  A consumer can always tell this apart from a fresh lookup.
- **Disabling.** Disabling geocoding or deleting data bumps a generation counter. A lookup still in flight then has its
  result dropped.

## Cache

- **Key:** `v1|<locale>|<lat cell>|<lon cell>`, with cells of about 50 m. A cached result is reused only when it is in
  the same cell **and** within the reuse radius (25 m by default) of the cached source coordinate. Nearby entries in
  other cells are never treated as exact.
- **Storage:** Core Data, inside the same file-protected store.
- **Limits:** TTL 24 h by default (1 h–7 days), at most 500 entries, with least-recently-used eviction. Expired
  entries are purged at launch, and "Delete all local data" clears the cache.
- **Display:** the dashboard and map show the address with its age and its distance from the current fix. It is
  marked *cached* or *stale* (older than 1 h or more than 250 m away) where that applies.

## Open legal check

Apple's terms for caching and redistributing MapKit results were not reviewed as part of this implementation. The
cache policy is deliberately conservative: short TTL, small size, on-device only. Because results are exported to the
user's own server, anyone distributing this app should review the current Apple Developer Program License Agreement
and the MapKit terms.

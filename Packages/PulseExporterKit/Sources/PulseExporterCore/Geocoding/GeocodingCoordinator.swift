import Foundation
import os

public struct GeocodingSettings: Codable, Sendable, Equatable {
    public var enabled = false
    /// The user read the privacy explanation (coordinates are sent to Apple) before enabling.
    public var privacyAcknowledged = false
    public var minIntervalS: Double = 300
    public var minDistanceM: Double = 250
    /// Only reasonably accurate fixes are worth an address.
    public var maxHorizontalAccuracyM: Double = 100
    public var cacheTTLHours: Double = 24
    public var cacheReuseRadiusM: Double = 25
    /// Lookups wait while more than this many events are waiting to upload (upload has priority).
    public var backlogThreshold: Int = 25
    /// BCP 47 locale for results; nil uses the system preference.
    public var locale: String?
    /// Also look up named points of interest around the coordinate (same throttling and cache as addresses).
    public var nearbyPlacesEnabled = true
    /// Search radius around the fix and how many of the closest places to send.
    public var nearbyRadiusM: Double = 150
    public var nearbyLimit = 10
    /// Nearby places mean little for a fuzzy fix: only looked up when the fix is at least this accurate.
    public var nearbyMaxAccuracyM: Double = 50

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, privacyAcknowledged, minIntervalS, minDistanceM, maxHorizontalAccuracyM, cacheTTLHours
        case cacheReuseRadiusM, backlogThreshold, locale, nearbyPlacesEnabled, nearbyRadiusM, nearbyLimit
        case nearbyMaxAccuracyM
    }

    /// Tolerates keys missing from settings saved by older builds: defaults are kept for those, so adding a setting
    /// never resets the user's existing ones.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ apply: (T) -> Void) {
            if let value = try? c.decodeIfPresent(T.self, forKey: key) { apply(value) }
        }
        read(.enabled) { self.enabled = $0 }
        read(.privacyAcknowledged) { self.privacyAcknowledged = $0 }
        read(.minIntervalS) { self.minIntervalS = $0 }
        read(.minDistanceM) { self.minDistanceM = $0 }
        read(.maxHorizontalAccuracyM) { self.maxHorizontalAccuracyM = $0 }
        read(.cacheTTLHours) { self.cacheTTLHours = $0 }
        read(.cacheReuseRadiusM) { self.cacheReuseRadiusM = $0 }
        read(.backlogThreshold) { self.backlogThreshold = $0 }
        read(.locale) { self.locale = $0 }
        read(.nearbyPlacesEnabled) { self.nearbyPlacesEnabled = $0 }
        read(.nearbyRadiusM) { self.nearbyRadiusM = $0 }
        read(.nearbyLimit) { self.nearbyLimit = $0 }
        read(.nearbyMaxAccuracyM) { self.nearbyMaxAccuracyM = $0 }
    }

    /// Whether a nearby-places lookup applies to a fix of this accuracy.
    public func wantsNearbyPlaces(accuracyM: Double) -> Bool {
        nearbyPlacesEnabled && nearbyLimit > 0 && accuracyM >= 0 && accuracyM <= nearbyMaxAccuracyM
    }

    public var cachePolicy: GeocodeCachePolicy {
        GeocodeCachePolicy(ttl: cacheTTLHours * 3600, reuseRadiusM: cacheReuseRadiusM)
    }
}

/// A recorded location event that could be geocoded.
public struct GeocodeCandidate: Sendable, Equatable {
    public var eventId: UUID
    public var eventType: EventType
    public var occurredAt: Date
    public var coordinate: Coordinate
    public var horizontalAccuracyM: Double

    public init(eventId: UUID, eventType: EventType, occurredAt: Date, coordinate: Coordinate, horizontalAccuracyM: Double) {
        self.eventId = eventId
        self.eventType = eventType
        self.occurredAt = occurredAt
        self.coordinate = coordinate
        self.horizontalAccuracyM = horizontalAccuracyM
    }
}

/// The latest resolved place, for the UI. Always carries the coordinate that was geocoded and when.
public struct ResolvedPlace: Sendable, Equatable {
    public var place: GeocodedPlace?
    public var geocodedCoordinate: Coordinate
    public var fetchedAt: Date
    public var provider: String
    public var fromCache: Bool
    public var forEventId: UUID

    public init(
        place: GeocodedPlace?, geocodedCoordinate: Coordinate, fetchedAt: Date, provider: String, fromCache: Bool,
        forEventId: UUID
    ) {
        self.place = place
        self.geocodedCoordinate = geocodedCoordinate
        self.fetchedAt = fetchedAt
        self.provider = provider
        self.fromCache = fromCache
        self.forEventId = forEventId
    }

    /// Display freshness relative to the current position. A result is "stale" when old or far from the current fix.
    public func freshness(currentCoordinate: Coordinate?, now: Date) -> (distanceM: Double?, ageS: Double, isStale: Bool) {
        let age = max(0, now.timeIntervalSince(fetchedAt))
        let distance = currentCoordinate.map { geocodedCoordinate.distance(to: $0) }
        return (distance, age, age > 3600 || (distance ?? 0) > 250)
    }
}

public struct GeocodingStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case disabled
        case idle
        case lookingUp
        case waitingForNetwork
        case waitingForUploadBacklog
        case throttled(until: Date)
    }

    public var state: State = .disabled
    public var lastSuccessAt: Date?
    /// Optional enrichment errors are reported here, never as upload failures.
    public var lastError: String?
    public var lastErrorAt: Date?
    public var lookups = 0
    public var failures = 0
    public var noResults = 0
    public var cacheHits = 0
    public var hasPendingCandidate = false

    public init() {}
}

/// Serializes reverse-geocoding lookups for recorded location events.
///
/// Guarantees:
/// - Never blocks recording or delivery: the location event is already persisted when `consider` is called; results
///   are published as separate `location.geocoded` events.
/// - At most one lookup in flight. Candidates are coalesced: only the latest pending one is kept, so going offline
///   never builds a backlog of historical lookups.
/// - Results from before `invalidate()` (disable, data deletion) are dropped.
public actor GeocodingCoordinator {
    public static let providerTimeout: Duration = .seconds(20)

    private let geocoder: any ReverseGeocoding
    private let cache: any GeocodeCaching
    private let time: any TimeSource
    private let sleeper: any Sleeper
    private let emit: @Sendable (EventDraft) async -> Void
    private let networkAvailable: @Sendable () async -> Bool
    private let uploadBacklog: @Sendable () async -> Int
    private let zonesContaining: @Sendable (Coordinate, Double) async -> [String]
    private let wake: WakeSignal<Void>

    public private(set) var settings: GeocodingSettings
    public private(set) var status = GeocodingStatus()
    public private(set) var latest: ResolvedPlace?

    private var pending: GeocodeCandidate?
    private var lastLookup: (coordinate: Coordinate, at: Date)?
    private var generation = 0
    private var worker: Task<Void, Never>?
    private var throttleBackoff: TimeInterval = 0
    private var statusObserver: (@Sendable (GeocodingStatus, ResolvedPlace?) -> Void)?

    public init(
        geocoder: any ReverseGeocoding, cache: any GeocodeCaching, settings: GeocodingSettings,
        time: any TimeSource = SystemTimeSource(), sleeper: any Sleeper = TaskSleeper(),
        networkAvailable: @escaping @Sendable () async -> Bool, uploadBacklog: @escaping @Sendable () async -> Int,
        zonesContaining: @escaping @Sendable (Coordinate, Double) async -> [String] = { _, _ in [] },
        emit: @escaping @Sendable (EventDraft) async -> Void
    ) {
        self.geocoder = geocoder
        self.cache = cache
        self.settings = settings
        self.time = time
        self.sleeper = sleeper
        self.networkAvailable = networkAvailable
        self.uploadBacklog = uploadBacklog
        self.zonesContaining = zonesContaining
        self.emit = emit
        self.wake = WakeSignal(sleeper: sleeper)
        self.status.state = settings.enabled ? .idle : .disabled
    }

    public func setStatusObserver(_ observer: (@Sendable (GeocodingStatus, ResolvedPlace?) -> Void)?) {
        statusObserver = observer
        observer?(status, latest)
    }

    public func updateSettings(_ new: GeocodingSettings) {
        let wasEnabled = settings.enabled
        settings = new
        if !new.enabled {
            invalidate()
            status.state = .disabled
        } else if !wasEnabled {
            status.state = .idle
        }
        publish()
    }

    /// Drops pending work and any in-flight result (they belong to an older generation).
    public func invalidate() {
        generation += 1
        pending = nil
        lastLookup = nil
        latest = nil
        worker?.cancel()
        worker = nil
        status.hasPendingCandidate = false
        if settings.enabled { status.state = .idle }
        publish()
    }

    public func networkChanged(available: Bool) {
        if available { Task { await wake.signal(()) } }
    }

    public func backlogChanged() {
        Task { await wake.signal(()) }
    }

    /// A cached address for a new observation, if one exists within the reuse radius and TTL. Attached with explicit
    /// provenance; never a substitute for an exact lookup.
    public func cachedAddress(for coordinate: Coordinate) async -> AttachedAddress? {
        guard settings.enabled, let hit = await cacheHit(for: coordinate), var place = hit.entry.place else { return nil }
        place.nearbyPlaces = nil  // the address only: nearby places travel in location.geocoded
        guard !place.isEmpty else { return nil }  // an entry holding nearby places but no address
        let now = time.now()
        return AttachedAddress(
            provider: hit.entry.provider, locale: hit.entry.locale, place: place, fetchedAt: hit.entry.fetchedAt,
            sourceLatitude: hit.entry.coordinate.latitude, sourceLongitude: hit.entry.coordinate.longitude,
            distanceM: hit.distance, ageS: max(0, now.timeIntervalSince(hit.entry.fetchedAt)))
    }

    /// Offers a recorded location event. Returns true when it became the pending candidate.
    @discardableResult
    public func consider(_ candidate: GeocodeCandidate) -> Bool {
        guard settings.enabled, candidate.coordinate.isValid,
            candidate.horizontalAccuracyM >= 0, candidate.horizontalAccuracyM <= settings.maxHorizontalAccuracyM
        else { return false }
        if let last = lastLookup {
            let elapsed = time.now().timeIntervalSince(last.at)
            let moved = last.coordinate.distance(to: candidate.coordinate)
            guard elapsed >= settings.minIntervalS, moved >= settings.minDistanceM else { return false }
        }
        if let current = pending, current.occurredAt > candidate.occurredAt { return false }  // keep the newest
        pending = candidate
        status.hasPendingCandidate = true
        startWorkerIfNeeded()
        Task { await wake.signal(()) }
        publish()
        return true
    }

    // MARK: Worker

    private func startWorkerIfNeeded() {
        guard worker == nil else { return }
        let gen = generation
        worker = Task { [weak self] in
            await self?.runWorker(generation: gen)
        }
    }

    private func runWorker(generation gen: Int) async {
        defer { if gen == generation { worker = nil } }
        while !Task.isCancelled, gen == generation, settings.enabled, let candidate = pending {
            if case .throttled(let until) = status.state {
                if until > time.now() {
                    let woken: Void? = await wake.wait(timeout: .seconds(until.timeIntervalSince(time.now())))
                    if gen != generation { return }
                    // Woken early (new candidate, network change) while still throttled: keep waiting.
                    if woken != nil, until > time.now() { continue }
                }
                status.state = .idle
                continue
            }
            if !(await networkAvailable()) {
                setState(.waitingForNetwork)
                _ = await wake.wait(timeout: .seconds(300))
                continue
            }
            if await uploadBacklog() > settings.backlogThreshold {
                setState(.waitingForUploadBacklog)
                _ = await wake.wait(timeout: .seconds(60))
                continue
            }
            pending = nil
            status.hasPendingCandidate = false
            await process(candidate, generation: gen)
        }
        if gen == generation, settings.enabled, pending == nil { setState(.idle) }
    }

    private func process(_ candidate: GeocodeCandidate, generation gen: Int) async {
        let locale = settings.locale
        // A suitable cached result avoids a network request but is still published with "hit" provenance. An entry
        // cached before nearby places were looked up is refreshed when this fix qualifies for them.
        let wantsNearby =
            geocoder.supportsNearbyPlaces && settings.wantsNearbyPlaces(accuracyM: candidate.horizontalAccuracyM)
        if let hit = await cacheHit(for: candidate.coordinate),
            !(wantsNearby && hit.entry.place != nil && hit.entry.place?.nearbyPlaces == nil)
        {
            guard gen == generation else { return }
            status.cacheHits += 1
            lastLookup = (candidate.coordinate, time.now())
            await publishResult(
                candidate: candidate, place: hit.entry.place, resultCount: hit.entry.resultCount,
                provider: hit.entry.provider, locale: hit.entry.locale, cacheStatus: "hit",
                cacheFetchedAt: hit.entry.fetchedAt, cacheDistance: hit.distance,
                geocodedCoordinate: hit.entry.coordinate, fetchedAt: hit.entry.fetchedAt)
            return
        }

        setState(.lookingUp)
        status.lookups += 1
        let result: Result<[GeocodedPlace], GeocodingError>
        do {
            result = .success(try await geocoder.reverseGeocode(candidate.coordinate, locale: locale))
        } catch {
            result = .failure(error)
        }
        guard gen == generation, settings.enabled else { return }  // stale: disabled or data deleted meanwhile
        let now = time.now()

        switch result {
        case .success(let places):
            throttleBackoff = 0
            lastLookup = (candidate.coordinate, now)
            var best = places.first(where: { !$0.isEmpty })
            if best == nil { status.noResults += 1 }
            if wantsNearby {
                do {
                    let nearby = try await geocoder.nearbyPlaces(
                        around: candidate.coordinate, radiusM: settings.nearbyRadiusM)
                    guard gen == generation, settings.enabled else { return }
                    // Cached in full (closest first); each publication picks the closest to its own fix.
                    let stored = NearbyPlace.closest(nearby, to: candidate.coordinate, limit: Self.nearbyCacheLimit)
                    if best == nil, !stored.isEmpty { best = GeocodedPlace() }
                    best?.nearbyPlaces = stored
                } catch {
                    guard gen == generation, settings.enabled else { return }
                    // The address still counts; nearby places stay nil so a later fix here tries again.
                    recordFailure("Nearby places: \(Self.describe(error))", at: time.now())
                }
            }
            status.lastSuccessAt = now
            try? await cache.store(
                GeocodeCacheEntry(
                    key: SpatialKey.key(for: candidate.coordinate, locale: locale), coordinate: candidate.coordinate,
                    locale: locale, provider: geocoder.providerID, place: best, resultCount: places.count, fetchedAt: now),
                maxEntries: settings.cachePolicy.maxEntries)
            await publishResult(
                candidate: candidate, place: best, resultCount: places.count, provider: geocoder.providerID,
                locale: locale, cacheStatus: "miss", cacheFetchedAt: nil, cacheDistance: nil,
                geocodedCoordinate: candidate.coordinate, fetchedAt: now)
            setState(.idle)
        case .failure(.throttled):
            throttleBackoff = min(max(60, throttleBackoff * 2), 1800)
            recordFailure("Apple's geocoding service is rate limiting requests; retrying later.", at: now)
            if pending == nil { pending = candidate }  // retry the latest point, not every historical one
            status.hasPendingCandidate = pending != nil
            setState(.throttled(until: now.addingTimeInterval(throttleBackoff)))
        case .failure(.offline):
            recordFailure("Geocoding needs a network connection.", at: now)
            if pending == nil { pending = candidate }
            status.hasPendingCandidate = pending != nil
            setState(.waitingForNetwork)
        case .failure(.cancelled):
            setState(.idle)
        case .failure(.failed(let message)):
            // Not retried for the same point: the next qualifying location will try again.
            recordFailure(Redactor.redact(message), at: now)
            setState(.idle)
        }
    }

    /// How many nearby places a cache entry keeps (more than are sent, so a slightly different fix still gets its
    /// own closest ones).
    static let nearbyCacheLimit = 25

    static func describe(_ error: GeocodingError) -> String {
        switch error {
        case .throttled: "rate limited"
        case .offline: "offline"
        case .cancelled: "cancelled"
        case .failed(let message): Redactor.redact(message)
        }
    }

    private func publishResult(
        candidate: GeocodeCandidate, place: GeocodedPlace?, resultCount: Int, provider: String, locale: String?,
        cacheStatus: String, cacheFetchedAt: Date?, cacheDistance: Double?, geocodedCoordinate: Coordinate,
        fetchedAt: Date
    ) async {
        let completedAt = time.now()
        var place = place
        if let nearby = place?.nearbyPlaces {
            place?.nearbyPlaces =
                settings.wantsNearbyPlaces(accuracyM: candidate.horizontalAccuracyM)
                ? NearbyPlace.closest(nearby, to: candidate.coordinate, limit: settings.nearbyLimit) : nil
        }
        let zones = await zonesContaining(candidate.coordinate, candidate.horizontalAccuracyM)
        let payload = GeocodedPayload(
            originalEventId: candidate.eventId, originalEventType: candidate.eventType.rawValue,
            originalOccurredAt: candidate.occurredAt, sourceLatitude: candidate.coordinate.latitude,
            sourceLongitude: candidate.coordinate.longitude, sourceHorizontalAccuracyM: candidate.horizontalAccuracyM,
            completedAt: completedAt, provider: provider, locale: locale, cacheStatus: cacheStatus,
            cacheFetchedAt: cacheFetchedAt, cacheDistanceM: cacheDistance, place: place, resultCount: resultCount,
            zones: zones.isEmpty ? nil : zones)
        latest = ResolvedPlace(
            place: place, geocodedCoordinate: geocodedCoordinate, fetchedAt: fetchedAt, provider: provider,
            fromCache: cacheStatus == "hit", forEventId: candidate.eventId)
        publish()
        // Enrichment occurs when the lookup completes; the measurement time is kept in the payload.
        await emit(EventDraft(occurredAt: completedAt, payload: .locationGeocoded(payload)))
    }

    private func cacheHit(for coordinate: Coordinate) async -> (entry: GeocodeCacheEntry, distance: Double)? {
        let key = SpatialKey.key(for: coordinate, locale: settings.locale)
        guard let entry = try? await cache.lookup(key: key) else { return nil }
        let now = time.now()
        let policy = settings.cachePolicy
        guard now.timeIntervalSince(entry.fetchedAt) <= policy.ttl, entry.fetchedAt <= now.addingTimeInterval(60)
        else { return nil }
        let distance = entry.coordinate.distance(to: coordinate)
        guard distance <= policy.reuseRadiusM else { return nil }
        try? await cache.touch(key: key, at: now)
        return (entry, distance)
    }

    private func recordFailure(_ message: String, at date: Date) {
        status.failures += 1
        status.lastError = message
        status.lastErrorAt = date
        Logger.geocoding.notice("Geocoding failed: \(message, privacy: .public)")
    }

    private func setState(_ state: GeocodingStatus.State) {
        status.state = settings.enabled ? state : .disabled
        publish()
    }

    private func publish() {
        statusObserver?(status, latest)
    }
}

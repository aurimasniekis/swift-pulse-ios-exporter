import CoreData
import Foundation

public enum GeocodingError: Error, Sendable, Equatable {
    /// The provider rate-limited us (MapKit `loadingThrottled`).
    case throttled
    /// No network or the provider could not be reached.
    case offline
    case cancelled
    case failed(String)
}

/// A reverse-geocoding provider (Apple MapKit in the app; mocks in tests).
public protocol ReverseGeocoding: Sendable {
    /// Identifier recorded as provenance, e.g. `apple.mapkit.reverse_geocoding`.
    var providerID: String { get }
    /// Returns the places for the coordinate, best first; an empty array means "no result".
    func reverseGeocode(_ coordinate: Coordinate, locale: String?) async throws(GeocodingError) -> [GeocodedPlace]
    /// Whether `nearbyPlaces` is a real search. Without one, results carry no `nearby_places` at all (unknown),
    /// rather than an empty list (which would claim there is nothing nearby).
    var supportsNearbyPlaces: Bool { get }
    /// Named points of interest within `radiusM` of the coordinate, in any order (distances are computed by the
    /// caller).
    func nearbyPlaces(around coordinate: Coordinate, radiusM: Double) async throws(GeocodingError) -> [NearbyPlace]
}

extension ReverseGeocoding {
    public var supportsNearbyPlaces: Bool { false }

    public func nearbyPlaces(around coordinate: Coordinate, radiusM: Double) async throws(GeocodingError) -> [NearbyPlace] {
        []
    }
}

public struct GeocodeCacheEntry: Sendable, Equatable {
    public var key: String
    public var coordinate: Coordinate
    public var locale: String?
    public var provider: String
    /// Nil when the provider returned no result (cached negatively, so we do not ask again immediately).
    public var place: GeocodedPlace?
    public var resultCount: Int
    public var fetchedAt: Date

    public init(
        key: String, coordinate: Coordinate, locale: String?, provider: String, place: GeocodedPlace?, resultCount: Int,
        fetchedAt: Date
    ) {
        self.key = key
        self.coordinate = coordinate
        self.locale = locale
        self.provider = provider
        self.place = place
        self.resultCount = resultCount
        self.fetchedAt = fetchedAt
    }
}

/// Spatial cache key: a ~50 m grid cell plus locale. Only an entry in the *same* cell whose geocoded coordinate is
/// within the reuse radius counts as a hit, and hits are always reported with their distance — a cached address is
/// never presented as an exact match for a different point.
public enum SpatialKey {
    public static let cellSizeM: Double = 50
    private static let metresPerDegreeLatitude = 111_320.0

    public static func key(for c: Coordinate, locale: String?) -> String {
        let latStep = cellSizeM / metresPerDegreeLatitude
        let latCell = Int((c.latitude / latStep).rounded(.down))
        // Longitude step grows towards the poles; use the cell's own latitude band so the key is stable.
        let bandLatitude = (Double(latCell) + 0.5) * latStep
        let lonStep = cellSizeM / (metresPerDegreeLatitude * max(cos(bandLatitude * .pi / 180), 0.01))
        let lonCell = Int((c.longitude / lonStep).rounded(.down))
        return "v1|\(locale ?? "-")|\(latCell)|\(lonCell)"
    }
}

public struct GeocodeCachePolicy: Codable, Sendable, Equatable {
    public static let maxTTL: TimeInterval = 7 * 24 * 3600

    public var ttl: TimeInterval
    public var reuseRadiusM: Double
    public var maxEntries: Int

    public init(ttl: TimeInterval = 24 * 3600, reuseRadiusM: Double = 25, maxEntries: Int = 500) {
        self.ttl = min(max(ttl, 60), Self.maxTTL)
        self.reuseRadiusM = reuseRadiusM
        self.maxEntries = maxEntries
    }
}

public protocol GeocodeCaching: Sendable {
    func lookup(key: String) async throws(StorageError) -> GeocodeCacheEntry?
    func store(_ entry: GeocodeCacheEntry, maxEntries: Int) async throws(StorageError)
    func touch(key: String, at date: Date) async throws(StorageError)
    func purge(olderThan date: Date) async throws(StorageError)
    func removeAll() async throws(StorageError)
    func count() async throws(StorageError) -> Int
}

/// Core Data backed cache, bounded by entry count (least recently used are evicted) and purged by age.
public actor GeocodeCacheStore: GeocodeCaching {
    private let context: NSManagedObjectContext

    public init(stack: PersistentStack) {
        self.context = stack.newContext()
    }

    public func lookup(key: String) throws(StorageError) -> GeocodeCacheEntry? {
        try run { ctx in try Self.row(key, ctx).map(Self.entry(from:)) }
    }

    public func store(_ entry: GeocodeCacheEntry, maxEntries: Int) throws(StorageError) {
        try run { ctx in
            let row = try Self.row(entry.key, ctx) ?? NSManagedObject(entity: Self.entity(ctx), insertInto: ctx)
            row.setValue(entry.key, forKey: "key")
            row.setValue(entry.coordinate.latitude, forKey: "latitude")
            row.setValue(entry.coordinate.longitude, forKey: "longitude")
            row.setValue(entry.locale, forKey: "locale")
            row.setValue(entry.provider, forKey: "provider")
            row.setValue(try entry.place.map { try TelemetryJSON.storageEncoder().encode($0) }, forKey: "place")
            row.setValue(Int32(entry.resultCount), forKey: "resultCount")
            row.setValue(WireTime.micros(entry.fetchedAt), forKey: "fetchedAtMicros")
            row.setValue(WireTime.micros(entry.fetchedAt), forKey: "lastUsedAtMicros")
            try ctx.save()
            // Evict least recently used beyond the bound.
            let request = NSFetchRequest<NSManagedObject>(entityName: E.geocodeCache)
            request.sortDescriptors = [NSSortDescriptor(key: "lastUsedAtMicros", ascending: false)]
            request.fetchOffset = max(maxEntries, 1)
            let excess = try ctx.fetch(request)
            if !excess.isEmpty {
                excess.forEach(ctx.delete)
                try ctx.save()
            }
        }
    }

    public func touch(key: String, at date: Date) throws(StorageError) {
        try run { ctx in
            guard let row = try Self.row(key, ctx) else { return }
            row.setValue(WireTime.micros(date), forKey: "lastUsedAtMicros")
            try ctx.save()
        }
    }

    public func purge(olderThan date: Date) throws(StorageError) {
        let cutoff = WireTime.micros(date)
        try run { ctx in
            let request = NSFetchRequest<NSManagedObject>(entityName: E.geocodeCache)
            request.predicate = NSPredicate(format: "fetchedAtMicros < %lld", cutoff)
            let rows = try ctx.fetch(request)
            guard !rows.isEmpty else { return }
            rows.forEach(ctx.delete)
            try ctx.save()
        }
    }

    public func removeAll() throws(StorageError) {
        try run { ctx in
            try ctx.fetch(NSFetchRequest<NSManagedObject>(entityName: E.geocodeCache)).forEach(ctx.delete)
            try ctx.save()
        }
    }

    public func count() throws(StorageError) -> Int {
        try run { ctx in try ctx.count(for: NSFetchRequest<NSManagedObject>(entityName: E.geocodeCache)) }
    }

    private func run<T: Sendable>(_ body: @Sendable (NSManagedObjectContext) throws -> T) throws(StorageError) -> T {
        let ctx = context
        let result: Result<T, StorageError> = ctx.performAndWait {
            do { return .success(try body(ctx)) } catch {
                ctx.rollback()
                return .failure(classify(error) ?? .unavailable(describe(error)))
            }
        }
        return try result.get()
    }

    private static func entity(_ ctx: NSManagedObjectContext) -> NSEntityDescription {
        ctx.persistentStoreCoordinator?.managedObjectModel.entitiesByName[E.geocodeCache] ?? NSEntityDescription()
    }

    private static func row(_ key: String, _ ctx: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: E.geocodeCache)
        request.predicate = NSPredicate(format: "key == %@", key)
        request.fetchLimit = 1
        return try ctx.fetch(request).first
    }

    private static func entry(from row: NSManagedObject) -> GeocodeCacheEntry {
        let place = (row.value(forKey: "place") as? Data).flatMap {
            try? TelemetryJSON.storageDecoder().decode(GeocodedPlace.self, from: $0)
        }
        return GeocodeCacheEntry(
            key: row.value(forKey: "key") as? String ?? "",
            coordinate: Coordinate(
                latitude: row.value(forKey: "latitude") as? Double ?? 0,
                longitude: row.value(forKey: "longitude") as? Double ?? 0),
            locale: row.value(forKey: "locale") as? String,
            provider: row.value(forKey: "provider") as? String ?? "",
            place: place,
            resultCount: Int(row.value(forKey: "resultCount") as? Int32 ?? 0),
            fetchedAt: WireTime.date(micros: row.value(forKey: "fetchedAtMicros") as? Int64 ?? 0))
    }
}

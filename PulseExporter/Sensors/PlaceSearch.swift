import CoreLocation
import Foundation
import MapKit
import PulseExporterCore

/// A place found by the zone editor's search.
struct PlaceSearchResult: Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var subtitle: String?
    var coordinate: Coordinate
}

/// Text search for places and addresses (`MKLocalSearch`), used only when the user searches in the zone editor. The
/// query and the visible map region are sent to Apple; nothing else.
nonisolated enum PlaceSearch {
    static func search(_ query: String, near center: Coordinate?) async throws(GeocodingError) -> [PlaceSearchResult] {
        do {
            return try await run(query, near: center)
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw MapKitReverseGeocoder.map(error)
        }
    }

    @MainActor
    private final class SearchBox {
        var search: MKLocalSearch?
    }

    @MainActor
    private static func run(_ query: String, near center: Coordinate?) async throws -> [PlaceSearchResult] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.pointOfInterest, .address]
        if let center {
            // A hint, not a filter: results farther away are still returned.
            request.region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
                latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        let search = MKLocalSearch(request: request)
        let box = SearchBox()
        box.search = search
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[PlaceSearchResult], any Error>) in
                search.start { response, error in
                    if let error = error as NSError? {
                        if error.domain == MKError.errorDomain, error.code == Int(MKError.placemarkNotFound.rawValue) {
                            continuation.resume(returning: [])
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    continuation.resume(returning: (response?.mapItems ?? []).prefix(10).compactMap(result(from:)))
                }
            }
        } onCancel: {
            Task { @MainActor in box.search?.cancel() }
        }
    }

    @MainActor
    static func result(from item: MKMapItem) -> PlaceSearchResult? {
        let c = item.location.coordinate
        let coordinate = Coordinate(latitude: c.latitude, longitude: c.longitude)
        guard coordinate.isValid else { return nil }
        let short = item.address?.shortAddress
        let name = item.name ?? short ?? Format.coordinate(c.latitude, c.longitude)
        return PlaceSearchResult(name: name, subtitle: short == name ? nil : short, coordinate: coordinate)
    }
}

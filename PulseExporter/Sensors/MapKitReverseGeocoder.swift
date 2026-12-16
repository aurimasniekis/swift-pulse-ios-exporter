import CoreLocation
import Foundation
import MapKit
import PulseExporterCore

/// Reverse geocoding with iOS 26 `MKReverseGeocodingRequest`.
///
/// MapKit exposes name, full/short address, city (with context), region name/code and time zone. It does not expose
/// street, house number, postal code or sub-locality as separate fields, so those are never invented.
nonisolated final class MapKitReverseGeocoder: ReverseGeocoding {
    let providerID = "apple.mapkit.reverse_geocoding"

    func reverseGeocode(_ coordinate: Coordinate, locale: String?) async throws(GeocodingError) -> [GeocodedPlace] {
        do {
            return try await Self.lookup(coordinate, locale: locale)
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw Self.map(error)
        }
    }

    var supportsNearbyPlaces: Bool { true }

    /// Points of interest around the coordinate (`MKLocalPointsOfInterestRequest`): shops, cafés, transit, parks…
    func nearbyPlaces(around coordinate: Coordinate, radiusM: Double) async throws(GeocodingError) -> [NearbyPlace] {
        do {
            return try await Self.searchNearby(coordinate, radiusM: radiusM)
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw Self.map(error)
        }
    }

    @MainActor
    private final class SearchBox {
        var search: MKLocalSearch?
    }

    @MainActor
    private static func searchNearby(_ coordinate: Coordinate, radiusM: Double) async throws -> [NearbyPlace] {
        let request = MKLocalPointsOfInterestRequest(
            center: CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude), radius: radiusM)
        let search = MKLocalSearch(request: request)
        let box = SearchBox()
        box.search = search
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[NearbyPlace], any Error>) in
                search.start { response, error in
                    if let error = error as NSError? {
                        // MapKit reports "nothing here" as placemarkNotFound.
                        if error.domain == MKError.errorDomain, error.code == Int(MKError.placemarkNotFound.rawValue) {
                            continuation.resume(returning: [])
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    continuation.resume(returning: (response?.mapItems ?? []).compactMap(nearby(from:)))
                }
            }
        } onCancel: {
            Task { @MainActor in box.search?.cancel() }
        }
    }

    /// What MapKit reports as the name of an item that has none ("Unknown Location", localized). Read from MapKit
    /// itself rather than hard-coded, so it matches whatever language MapKit uses.
    @MainActor
    private static let placeholderName = MKMapItem(location: CLLocation(latitude: 0, longitude: 0), address: nil).name

    @MainActor
    static func nearby(from item: MKMapItem) -> NearbyPlace? {
        guard let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
            name != placeholderName
        else { return nil }
        let c = item.location.coordinate
        return NearbyPlace(
            name: name, category: item.pointOfInterestCategory.map { category($0.rawValue) }, latitude: c.latitude,
            longitude: c.longitude, distanceM: 0)
    }

    /// `MKPOICategoryPublicTransport` → `public_transport`; acronyms stay together (`EVCharger` → `ev_charger`,
    /// `ATM` → `atm`).
    nonisolated static func category(_ raw: String) -> String {
        let name = Array(raw.hasPrefix("MKPOICategory") ? String(raw.dropFirst("MKPOICategory".count)) : raw)
        var out = ""
        for (i, ch) in name.enumerated() {
            if ch.isUppercase, i > 0 {
                let previous = name[i - 1]
                let nextIsLower = i + 1 < name.count && name[i + 1].isLowercase
                if previous.isLowercase || previous.isNumber || (previous.isUppercase && nextIsLower) { out.append("_") }
            }
            out.append(contentsOf: ch.lowercased())
        }
        return out
    }

    /// Holds the in-flight request so cancellation (which arrives on another executor) can reach it on the main actor.
    @MainActor
    private final class RequestBox {
        var request: MKReverseGeocodingRequest?
    }

    @MainActor
    private static func lookup(_ coordinate: Coordinate, locale: String?) async throws -> [GeocodedPlace] {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let request = MKReverseGeocodingRequest(location: location) else {
            throw GeocodingError.failed("Invalid coordinate")
        }
        if let locale { request.preferredLocale = Locale(identifier: locale) }
        let box = RequestBox()
        box.request = request
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[GeocodedPlace], any Error>) in
                request.getMapItems { items, error in
                    if let error = error as NSError? {
                        if error.domain == MKError.errorDomain, error.code == Int(MKError.placemarkNotFound.rawValue) {
                            continuation.resume(returning: [])
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    // Converted to Sendable values here, on the main actor, before leaving MapKit's types behind.
                    continuation.resume(returning: (items ?? []).map(place(from:)).filter { !$0.isEmpty })
                }
            }
        } onCancel: {
            Task { @MainActor in box.request?.cancel() }
        }
    }

    @MainActor
    static func place(from item: MKMapItem) -> GeocodedPlace {
        let reps = item.addressRepresentations
        return GeocodedPlace(
            name: item.name, fullAddress: item.address?.fullAddress, shortAddress: item.address?.shortAddress,
            locality: reps?.cityName, localityWithContext: reps?.cityWithContext, region: reps?.regionName,
            regionCode: reps?.region?.identifier, timeZone: item.timeZone?.identifier)
    }

    static func map(_ error: any Error) -> GeocodingError {
        if let geocodingError = error as? GeocodingError { return geocodingError }
        let ns = error as NSError
        if ns.domain == MKError.errorDomain {
            switch MKError.Code(rawValue: UInt(ns.code)) {
            case .loadingThrottled: return .throttled
            case .serverFailure: return .failed("MapKit server failure")
            default: return .failed("MapKit error \(ns.code)")
            }
        }
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
                return .offline
            case NSURLErrorCancelled: return .cancelled
            default: break
            }
        }
        if ns.domain == kCLErrorDomain, ns.code == CLError.network.rawValue { return .offline }
        return .failed("\(ns.domain) \(ns.code)")
    }
}

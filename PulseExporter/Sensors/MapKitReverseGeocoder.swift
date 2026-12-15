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

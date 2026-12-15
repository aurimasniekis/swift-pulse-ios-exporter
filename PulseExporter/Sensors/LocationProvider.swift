import CoreLocation
import Foundation
import OSLog
import PulseExporterCore

/// Owns the single `CLLocationManager` and applies a `LocationSettings` to it.
///
/// Mechanisms used (all public API, all documented in docs/BACKGROUND_AND_CAPABILITIES.md):
/// - standard updates (foreground, and background when "Always" + background collection is enabled),
/// - significant-change monitoring and visit monitoring (can relaunch a terminated app),
/// - `CLServiceSession` to declare the authorization the feature needs,
/// - `CLBackgroundActivitySession` while continuous background collection is active and the user wants the
///   background location indicator (the session always shows it).
@MainActor
final class LocationProvider: NSObject {
    struct Status: Equatable {
        var authorization: CLAuthorizationStatus
        var accuracy: CLAccuracyAuthorization
        var servicesEnabled: Bool
        var standardRunning = false
        var significantChangeRunning = false
        var visitsRunning = false
        var backgroundUpdatesAllowed = false
    }

    private let manager = CLLocationManager()
    private let log = Logger(subsystem: LogSubsystem.name, category: "location")
    private var serviceSession: CLServiceSession?
    private var serviceSessionRequirement: CLServiceSession.AuthorizationRequirement?
    private var backgroundSession: CLBackgroundActivitySession?
    /// Whether this process has already ended a session left over from a previous run.
    private var endedInheritedSession = false
    private var oneShotPending = false

    var onLocations: (([CLLocation], _ trigger: String) -> Void)?
    var onVisit: ((CLVisit) -> Void)?
    var onAuthorizationChange: ((CLAuthorizationStatus, CLAccuracyAuthorization) -> Void)?
    var onError: ((String) -> Void)?
    var onPauseChange: ((Bool) -> Void)?

    private(set) var status: Status

    override init() {
        status = Status(
            authorization: manager.authorizationStatus, accuracy: manager.accuracyAuthorization,
            servicesEnabled: true)
        super.init()
        manager.delegate = self
    }

    var authorization: CLAuthorizationStatus { manager.authorizationStatus }
    var accuracyAuthorization: CLAccuracyAuthorization { manager.accuracyAuthorization }
    static var significantChangeAvailable: Bool { CLLocationManager.significantLocationChangeMonitoringAvailable() }
    static var regionMonitoringAvailable: Bool { CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) }

    func requestWhenInUse() { manager.requestWhenInUseAuthorization() }
    /// iOS shows the "Always" upgrade prompt at most once; afterwards the user must change it in Settings.
    func requestAlways() { manager.requestAlwaysAuthorization() }

    /// Applies settings. `collecting == false` stops every mechanism and ends the sessions.
    func apply(_ settings: LocationSettings, collecting: Bool, inForeground: Bool, backgroundEnabled: Bool, showsIndicator: Bool) {
        let auth = manager.authorizationStatus
        let authorized = auth == .authorizedAlways || auth == .authorizedWhenInUse
        guard collecting, authorized else {
            stopAll()
            return
        }
        let always = auth == .authorizedAlways
        let wantsBackground = backgroundEnabled && always

        let requirement: CLServiceSession.AuthorizationRequirement = backgroundEnabled ? .always : .whenInUse
        if serviceSessionRequirement != requirement {
            serviceSession?.invalidate()
            serviceSession = CLServiceSession(authorization: requirement)
            serviceSessionRequirement = requirement
        }

        manager.desiredAccuracy = PlatformMapping.desiredAccuracy(settings.accuracy)
        manager.distanceFilter = settings.distanceFilterM ?? kCLDistanceFilterNone
        manager.activityType = PlatformMapping.activityType(settings.activityHint)
        manager.pausesLocationUpdatesAutomatically = settings.pausesAutomatically

        let standardInBackground = wantsBackground && settings.standardUpdatesInBackground
        // Both flags are read when updates start; changing them on a running session does not reliably change the
        // background indicator. Restart standard updates when either changes.
        let flagsChanged =
            manager.allowsBackgroundLocationUpdates != standardInBackground
            || manager.showsBackgroundLocationIndicator != showsIndicator
        manager.allowsBackgroundLocationUpdates = standardInBackground
        manager.showsBackgroundLocationIndicator = showsIndicator

        let runStandard = inForeground ? settings.standardUpdatesInForeground : standardInBackground
        if runStandard {
            if flagsChanged, status.standardRunning { manager.stopUpdatingLocation() }
            manager.startUpdatingLocation()
            // iOS shows the blue location pill for as long as a background activity session exists, regardless of
            // `showsBackgroundLocationIndicator`. With "Always" access the session is not required for background
            // updates (`allowsBackgroundLocationUpdates` is), so hold one only when the user wants the indicator.
            // It must be created while in the foreground.
            if standardInBackground, showsIndicator, backgroundSession == nil, inForeground {
                backgroundSession = CLBackgroundActivitySession()
            }
        } else {
            manager.stopUpdatingLocation()
        }
        if !showsIndicator, backgroundSession == nil, !endedInheritedSession {
            // An active background activity session survives termination, and on this device it was observed to
            // keep the blue pill (and tap-to-relaunch) after the app stopped creating sessions. Creating a session
            // resumes the inherited one; invalidating it ends it immediately, as the API documents.
            endedInheritedSession = true
            CLBackgroundActivitySession().invalidate()
        }
        if !standardInBackground || !showsIndicator {
            backgroundSession?.invalidate()
            backgroundSession = nil
        }

        let runSignificant = wantsBackground && settings.significantChange && Self.significantChangeAvailable
        if runSignificant { manager.startMonitoringSignificantLocationChanges() } else {
            manager.stopMonitoringSignificantLocationChanges()
        }
        let runVisits = wantsBackground && settings.visits
        if runVisits { manager.startMonitoringVisits() } else { manager.stopMonitoringVisits() }

        status.standardRunning = runStandard
        status.significantChangeRunning = runSignificant
        status.visitsRunning = runVisits
        status.backgroundUpdatesAllowed = standardInBackground
        log.info(
            "Applied location settings: standard=\(runStandard) sig=\(runSignificant) visits=\(runVisits) bg=\(standardInBackground)")
    }

    /// One fix for the dashboard / connection context. Delivered through `onLocations` with trigger `one_shot`.
    func requestOneShot() {
        let auth = manager.authorizationStatus
        guard auth == .authorizedAlways || auth == .authorizedWhenInUse else { return }
        oneShotPending = true
        manager.requestLocation()
    }

    func stopAll() {
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        manager.stopMonitoringVisits()
        manager.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
        serviceSession?.invalidate()
        serviceSession = nil
        serviceSessionRequirement = nil
        status.standardRunning = false
        status.significantChangeRunning = false
        status.visitsRunning = false
        status.backgroundUpdatesAllowed = false
    }

    private var currentTrigger: String {
        if oneShotPending && !status.standardRunning { return "one_shot" }
        if status.standardRunning { return "standard" }
        if status.significantChangeRunning { return "significant_change" }
        return "standard"
    }
}

extension LocationProvider: @MainActor CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let trigger = currentTrigger
        oneShotPending = false
        onLocations?(locations, trigger)
    }

    func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        onVisit?(visit)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        oneShotPending = false
        if let clError = error as? CLError, clError.code == .locationUnknown { return }  // transient, keeps trying
        log.error("Location error: \(error.localizedDescription, privacy: .public)")
        onError?(error.localizedDescription)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        status.authorization = manager.authorizationStatus
        status.accuracy = manager.accuracyAuthorization
        onAuthorizationChange?(manager.authorizationStatus, manager.accuracyAuthorization)
    }

    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) { onPauseChange?(true) }
    func locationManagerDidResumeLocationUpdates(_ manager: CLLocationManager) { onPauseChange?(false) }
}

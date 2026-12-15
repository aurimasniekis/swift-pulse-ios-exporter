import CoreMotion
import Foundation
import PulseExporterCore

/// Barometer readings from `CMAltimeter`, kept as "latest value" and attached to location samples on demand.
///
/// The sensor reports about once per second; recording each reading would flood the queue, so the app only attaches
/// the most recent one (with its own timestamp and age) to the location samples it records anyway.
@MainActor
final class BarometerProvider {
    private struct Relative {
        var pressureKpa: Double
        var relativeAltitudeM: Double
        var at: Date
    }

    private struct Absolute {
        var altitudeM: Double
        var accuracyM: Double
        var precisionM: Double
        var at: Date
    }

    /// Readings older than this are not attached (for example after the app was suspended).
    static let maximumAge: TimeInterval = 120
    /// Absolute altitude is attached only when it was observed within this window of the pressure reading.
    static let pairingWindow: TimeInterval = 5

    static var relativeAvailable: Bool { CMAltimeter.isRelativeAltitudeAvailable() }
    static var absoluteAvailable: Bool { CMAltimeter.isAbsoluteAltitudeAvailable() }
    static var authorization: CMAuthorizationStatus { CMAltimeter.authorizationStatus() }

    private let altimeter = CMAltimeter()
    private var running = false
    private var sessionStartedAt: Date?
    private var relative: Relative?
    private var absolute: Absolute?

    func start() {
        guard Self.relativeAvailable, !running else { return }
        running = true
        sessionStartedAt = Date()
        relative = nil
        absolute = nil
        // Both handlers are delivered on the main queue, which is what `MainActor.assumeIsolated` relies on.
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
            guard let data else { return }
            let pressure = data.pressure.doubleValue
            let altitude = data.relativeAltitude.doubleValue
            MainActor.assumeIsolated {
                self?.relative = Relative(pressureKpa: pressure, relativeAltitudeM: altitude, at: Date())
            }
        }
        if Self.absoluteAvailable {
            altimeter.startAbsoluteAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let data else { return }
                let reading = (data.altitude, data.accuracy, data.precision)
                MainActor.assumeIsolated {
                    self?.absolute = Absolute(
                        altitudeM: reading.0, accuracyM: reading.1, precisionM: reading.2, at: Date())
                }
            }
        }
    }

    func stop() {
        guard running else { return }
        altimeter.stopRelativeAltitudeUpdates()
        if Self.absoluteAvailable { altimeter.stopAbsoluteAltitudeUpdates() }
        running = false
        sessionStartedAt = nil
        relative = nil
        absolute = nil
    }

    /// The latest reading for an event that occurred at `eventTime`, or nil when there is no recent one.
    func attachment(for eventTime: Date) -> AttachedBarometer? {
        guard running, let relative, abs(eventTime.timeIntervalSince(relative.at)) <= Self.maximumAge else { return nil }
        let paired = absolute.flatMap { abs($0.at.timeIntervalSince(relative.at)) <= Self.pairingWindow ? $0 : nil }
        // Negative accuracy means iOS could not estimate the absolute altitude.
        let usableAbsolute = paired.flatMap { $0.accuracyM >= 0 ? $0 : nil }
        return AttachedBarometer(
            pressureKpa: relative.pressureKpa, relativeAltitudeM: relative.relativeAltitudeM,
            relativeSessionStartedAt: sessionStartedAt, absoluteAltitudeM: usableAbsolute?.altitudeM,
            absoluteAltitudeAccuracyM: usableAbsolute?.accuracyM, absoluteAltitudePrecisionM: usableAbsolute?.precisionM,
            observedAt: relative.at, ageS: max(0, eventTime.timeIntervalSince(relative.at)))
    }
}

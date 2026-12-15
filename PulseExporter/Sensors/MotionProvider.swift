import CoreMotion
import Foundation
import PulseExporterCore

/// Motion activity classification and pedometer summaries. No raw accelerometer/gyroscope streaming.
@MainActor
final class MotionProvider {
    struct ActivityReading: Equatable {
        var activities: [String]
        var confidence: String
        var startDate: Date
    }

    struct PedometerSummary: Sendable {
        var steps: Int?
        var distanceM: Double?
        var floorsAscended: Int?
        var floorsDescended: Int?
    }

    private let activityManager = CMMotionActivityManager()
    private let pedometer = CMPedometer()
    private var running = false
    private(set) var last: ActivityReading?

    var onActivity: ((ActivityReading) -> Void)?

    static var activityAvailable: Bool { CMMotionActivityManager.isActivityAvailable() }
    static var pedometerAvailable: Bool { CMPedometer.isStepCountingAvailable() }
    static var authorization: CMAuthorizationStatus { CMMotionActivityManager.authorizationStatus() }

    /// Starting updates (or a query) is what triggers the system permission prompt.
    func start() {
        guard Self.activityAvailable, !running else { return }
        running = true
        activityManager.startActivityUpdates(to: .main) { [weak self] activity in
            guard let activity else { return }
            MainActor.assumeIsolated { self?.handle(activity) }
        }
    }

    func stop() {
        guard running else { return }
        activityManager.stopActivityUpdates()
        running = false
    }

    /// Recent history after a background wake, so adaptive mode can react without waiting for new samples.
    func latestActivity(since: Date) async -> ActivityReading? {
        guard Self.activityAvailable, Self.authorization == .authorized else { return nil }
        return await withCheckedContinuation { continuation in
            activityManager.queryActivityStarting(from: since, to: Date(), to: .main) { activities, _ in
                let reading = activities?.last.map {
                    ActivityReading(
                        activities: PlatformMapping.activities($0), confidence: PlatformMapping.confidence($0.confidence),
                        startDate: $0.startDate)
                }
                continuation.resume(returning: reading)
            }
        }
    }

    func pedometerSummary(from start: Date, to end: Date) async -> PedometerSummary? {
        guard Self.pedometerAvailable, CMPedometer.authorizationStatus() == .authorized else { return nil }
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { data, _ in
                let summary = data.map {
                    PedometerSummary(
                        steps: $0.numberOfSteps.intValue, distanceM: $0.distance?.doubleValue,
                        floorsAscended: $0.floorsAscended?.intValue, floorsDescended: $0.floorsDescended?.intValue)
                }
                continuation.resume(returning: summary)
            }
        }
    }

    private func handle(_ activity: CMMotionActivity) {
        let reading = ActivityReading(
            activities: PlatformMapping.activities(activity), confidence: PlatformMapping.confidence(activity.confidence),
            startDate: activity.startDate)
        // Only changes of classification or confidence are interesting.
        if let last, last.activities == reading.activities, last.confidence == reading.confidence { return }
        last = reading
        onActivity?(reading)
    }
}

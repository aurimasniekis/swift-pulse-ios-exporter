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

    nonisolated struct PedometerSummary: Sendable {
        var steps: Int?
        var distanceM: Double?
        var floorsAscended: Int?
        var floorsDescended: Int?
    }

    private let activityManager = CMMotionActivityManager()
    private let pedometer = CMPedometer()
    private var running = false
    private var stabilizer = ActivityStabilizer()
    private var confirmTask: Task<Void, Never>?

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
        confirmTask?.cancel()
        confirmTask = nil
        stabilizer.reset()
    }

    /// Recent history after a background wake, so adaptive mode can react without waiting for new samples.
    func latestActivity(since: Date) async -> ActivityReading? {
        guard Self.activityAvailable, Self.authorization == .authorized else { return nil }
        return await withCheckedContinuation { continuation in
            activityManager.queryActivityStarting(from: since, to: Date(), to: .main) { activities, _ in
                // Skip trailing updates without a classification (Core Motion emits many).
                let reading = activities?.last(where: { !PlatformMapping.activities($0).isEmpty }).map {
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
            // CMPedometer calls back on a private background queue: the handler must not be main-actor isolated
            // (it would trap the runtime's isolation check, as seen on device).
            pedometer.queryPedometerData(from: start, to: end) { @Sendable data, _ in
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
        let observation = ActivityObservation(
            activities: PlatformMapping.activities(activity), confidence: PlatformMapping.confidence(activity.confidence),
            startDate: activity.startDate)
        deliver(stabilizer.offer(observation, at: Date()))
        scheduleConfirmation()
    }

    /// Core Motion only calls back on change, so a candidate that simply holds needs a timer to be accepted.
    private func scheduleConfirmation() {
        confirmTask?.cancel()
        guard let due = stabilizer.pendingDue else { return }
        confirmTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow) + 0.05))
            guard !Task.isCancelled, let self else { return }
            self.deliver(self.stabilizer.confirmIfDue(at: Date()))
            self.scheduleConfirmation()
        }
    }

    private func deliver(_ accepted: ActivityObservation?) {
        guard let accepted else { return }
        onActivity?(ActivityReading(activities: accepted.activities, confidence: accepted.confidence, startDate: accepted.startDate))
    }
}

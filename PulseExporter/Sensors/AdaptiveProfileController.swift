import Foundation
import PulseExporterCore

/// Feeds the pure `AdaptiveProfileEngine` from live inputs and re-evaluates when a dwell timer is due.
/// Only runs while iOS gives the app execution time; see docs/BACKGROUND_AND_CAPABILITIES.md.
@MainActor
final class AdaptiveProfileController {
    private(set) var engine: AdaptiveProfileEngine
    private(set) var inputs = PolicyInputs()
    private var timer: Task<Void, Never>?
    /// Reference point for "stationary": first position of the current dwell.
    private var anchor: (coordinate: Coordinate, at: Date)?
    var onDecision: ((ProfileDecision) -> Void)?

    static let stationaryRadiusM = 100.0

    init(settings: AdaptiveRuleSettings) {
        engine = AdaptiveProfileEngine(settings: settings)
    }

    var current: EffectiveProfile? { engine.current }

    func updateSettings(_ settings: AdaptiveRuleSettings) {
        engine.settings = settings
        evaluate()
    }

    func reset() {
        engine = AdaptiveProfileEngine(settings: engine.settings)
        timer?.cancel()
    }

    func update(_ mutate: (inout PolicyInputs) -> Void) {
        mutate(&inputs)
        evaluate()
    }

    /// Location-derived inputs: speed (for the no-motion fallback) and stationary dwell.
    func noteLocation(_ reading: LocationReading) {
        if let speed = reading.speedMps {
            inputs.speed = Observed(SpeedSample(speedMps: speed, speedAccuracyMps: reading.speedAccuracyMps), at: reading.timestamp)
        }
        if let anchor, anchor.coordinate.distance(to: reading.coordinate) <= Self.stationaryRadiusM {
            if reading.timestamp.timeIntervalSince(anchor.at) >= engine.settings.stationaryAfterS, inputs.stationarySince == nil {
                inputs.stationarySince = anchor.at
            }
        } else {
            anchor = (reading.coordinate, reading.timestamp)
            if !(inputs.activity?.value.activities.contains("stationary") ?? false) { inputs.stationarySince = nil }
        }
        evaluate()
    }

    func noteActivity(_ reading: MotionProvider.ActivityReading, observedAt: Date) {
        let snapshot = ActivitySnapshot(activities: Set(reading.activities), confidence: reading.confidence)
        inputs.activity = Observed(snapshot, at: observedAt)
        if reading.activities.contains("stationary") {
            if inputs.stationarySince == nil { inputs.stationarySince = reading.startDate }
        } else if snapshot.isActiveMotion || snapshot.isAutomotive {
            inputs.stationarySince = nil
            anchor = nil
        }
        evaluate()
    }

    func evaluate(now: Date = Date()) {
        if let decision = engine.evaluate(inputs, now: now) {
            onDecision?(decision)
        }
        scheduleTimer(now: now)
    }

    private func scheduleTimer(now: Date) {
        timer?.cancel()
        guard let due = engine.pendingChangeDue else { return }
        let delay = max(1, due.timeIntervalSince(now))
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.evaluate()
        }
    }
}

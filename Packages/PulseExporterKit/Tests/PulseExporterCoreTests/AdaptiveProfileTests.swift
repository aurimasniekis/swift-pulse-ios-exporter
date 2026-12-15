import Foundation
import Testing

@testable import PulseExporterCore

@Suite("Adaptive profile policy")
struct AdaptiveProfileTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    func inputs(
        charging: ChargeState? = .unplugged, battery: Double? = 80, lowPower: Bool = false,
        thermal: ThermalLevel = .nominal, motion: Bool = true, activity: Set<String>? = nil,
        confidence: String = "high", activityAt: TimeInterval = 0, speed: Double? = nil, speedAt: TimeInterval = 0,
        stationarySince: TimeInterval? = nil, visitOpen: Bool = false
    ) -> PolicyInputs {
        PolicyInputs(
            chargeState: charging.map { Observed($0, at: t0) },
            batteryPercent: battery.map { Observed($0, at: t0) },
            lowPowerMode: lowPower, thermal: thermal, motionAvailable: motion,
            activity: activity.map { Observed(ActivitySnapshot(activities: $0, confidence: confidence), at: at(activityAt)) },
            speed: speed.map { Observed(SpeedSample(speedMps: $0, speedAccuracyMps: 1), at: at(speedAt)) },
            stationarySince: stationarySince.map(at), visitOpen: visitOpen)
    }

    /// Engine already settled on `start` long ago, so dwell/rate limits start fresh.
    func engine(start: TrackingProfile = .balanced, _ configure: (inout AdaptiveRuleSettings) -> Void = { _ in }) -> AdaptiveProfileEngine {
        var settings = AdaptiveRuleSettings()
        configure(&settings)
        var e = AdaptiveProfileEngine(settings: settings)
        var initial = inputs()
        if start == .lowPower { initial = inputs(stationarySince: -10_000) }
        _ = e.evaluate(initial, now: at(-5_000))
        if start != .balanced && start != .lowPower {
            Issue.record("unsupported start profile in helper")
        }
        return e
    }

    @Test func firstEvaluationAppliesImmediately() {
        var e = AdaptiveProfileEngine()
        let d = e.evaluate(inputs(charging: .charging, activity: ["automotive"]), now: t0)
        #expect(d?.to == EffectiveProfile(.highAccuracy, activityHint: .automotive))
        #expect(d?.rule == .initial)
        #expect(d?.from == nil)
    }

    @Test(arguments: [
        // (description, inputs, expected profile, expected rule)
        ("charging + driving", true, false, ThermalLevel.nominal, ["automotive"], TrackingProfile.highAccuracy, AdaptiveRule.chargingDriving),
        ("driving on battery", false, false, .nominal, ["automotive"], .drivingBalanced, .driving),
        ("walking", false, false, .nominal, ["walking"], .balanced, .activeMotion),
        ("thermal beats charging+driving", true, false, .serious, ["automotive"], .lowPower, .thermal),
        ("low power mode on battery", false, true, .nominal, ["automotive"], .lowPower, .lowPowerMode),
        ("low power mode ignored while charging", true, true, .nominal, ["automotive"], .highAccuracy, .chargingDriving),
    ])
    func rulePrecedence(_ name: String, _ charging: Bool, _ lowPower: Bool, _ thermal: ThermalLevel, _ activity: [String], _ profile: TrackingProfile, _ rule: AdaptiveRule) {
        var e = engine()
        let i = inputs(charging: charging ? .charging : .unplugged, lowPower: lowPower, thermal: thermal, activity: Set(activity), activityAt: 0)
        // Evaluate repeatedly past every dwell so the steady-state decision is visible.
        var last: ProfileDecision?
        for s in stride(from: 0.0, through: 400, by: 10) {
            if let d = e.evaluate(i, now: at(s)) { last = d }
        }
        #expect(e.current?.profile == profile, "\(name)")
        #expect(last?.rule == rule, "\(name)")
    }

    @Test func lowBatteryDowngradesImmediately() {
        var e = engine()
        let d = e.evaluate(inputs(battery: 15), now: t0)
        #expect(d?.to.profile == .lowPower)
        #expect(d?.rule == .lowBattery)
        #expect(d?.reason.contains("15") == true)
    }

    @Test func upgradeWaitsForDwell() {
        var e = engine()
        let driving = inputs(charging: .charging, activity: ["automotive"])
        #expect(e.evaluate(driving, now: at(0)) == nil)
        #expect(e.evaluate(driving, now: at(29)) == nil)
        #expect(e.pendingChangeDue == at(30))
        let d = e.evaluate(driving, now: at(30))
        #expect(d?.to.profile == .highAccuracy)
        #expect(d?.from?.profile == .balanced)
    }

    @Test func leavingDrivingNeedsLongerDwellToAbsorbTrafficLights() {
        var e = engine()
        let driving = inputs(activity: ["automotive"])
        _ = e.evaluate(driving, now: at(0))
        _ = e.evaluate(driving, now: at(30))
        #expect(e.current?.profile == .drivingBalanced)
        // Stopped at a light: motion says stationary for 90 s, then automotive again.
        let stopped = inputs(activity: ["stationary"], activityAt: 100)
        #expect(e.evaluate(stopped, now: at(100)) == nil)
        #expect(e.evaluate(stopped, now: at(190)) == nil)
        #expect(e.evaluate(inputs(activity: ["automotive"], activityAt: 200), now: at(200)) == nil)
        #expect(e.current?.profile == .drivingBalanced)
        // Really parked: after 180 s of non-automotive it downgrades.
        _ = e.evaluate(inputs(activity: ["stationary"], activityAt: 300), now: at(300))
        let d = e.evaluate(inputs(activity: ["stationary"], activityAt: 300), now: at(480))
        #expect(d?.to.profile == .balanced)
    }

    @Test func rateLimitsNonSafetyChanges() {
        var e = engine { $0.upgradeDwellS = 0; $0.downgradeDwellS = 0; $0.leaveDrivingDwellS = 0 }
        #expect(e.evaluate(inputs(activity: ["automotive"]), now: at(0))?.to.profile == .drivingBalanced)
        // Immediately flipping back is held by the 60 s minimum interval…
        #expect(e.evaluate(inputs(activity: ["walking"]), now: at(10)) == nil)
        #expect(e.evaluate(inputs(activity: ["walking"], activityAt: 61), now: at(61))?.to.profile == .balanced)
        // …but safety rules bypass it.
        #expect(e.evaluate(inputs(thermal: .critical), now: at(62))?.rule == .thermal)
    }

    @Test func speedFallbackWhenMotionUnavailable() {
        var e = engine()
        let fast = { (s: TimeInterval) in self.inputs(motion: false, speed: 15, speedAt: s) }
        #expect(e.evaluate(fast(0), now: at(0)) == nil)
        #expect(e.evaluate(fast(30), now: at(30)) == nil)  // not yet sustained 60 s
        var decision: ProfileDecision?
        for s in stride(from: 60.0, through: 120, by: 10) {
            decision = e.evaluate(fast(s), now: at(s)) ?? decision
        }
        #expect(decision?.to.profile == .drivingBalanced)
        #expect(decision?.snapshot.drivingSource == "speed")
        #expect(decision?.reason.contains("inferred from speed") == true)
    }

    @Test func staleInputsAreIgnored() {
        var e = engine()
        // Automotive observed 20 minutes ago: too old to count.
        let stale = inputs(activity: ["automotive"], activityAt: -1200)
        for s in stride(from: 0.0, through: 400, by: 10) { _ = e.evaluate(stale, now: at(s)) }
        #expect(e.current?.profile == .balanced)
    }

    @Test func stationaryAndVisitsDowngradeToLowPower() {
        var e = engine()
        var d: ProfileDecision?
        for s in stride(from: 0.0, through: 400, by: 10) {
            d = e.evaluate(inputs(stationarySince: -400), now: at(s)) ?? d
        }
        #expect(d?.to.profile == .lowPower)
        #expect(d?.rule == .stationary)

        var visit = engine()
        var v: ProfileDecision?
        for s in stride(from: 0.0, through: 400, by: 10) { v = visit.evaluate(inputs(visitOpen: true), now: at(s)) ?? v }
        #expect(v?.reason == "At a visit")
    }

    @Test func disabledRulesAreSkipped() {
        var e = engine { $0.chargingDrivingRule = false }
        let i = inputs(charging: .charging, activity: ["automotive"])
        for s in stride(from: 0.0, through: 400, by: 10) { _ = e.evaluate(i, now: at(s)) }
        #expect(e.current?.profile == .drivingBalanced)
    }

    @Test func decisionSnapshotCarriesObservationTimes() throws {
        var e = AdaptiveProfileEngine()
        let decision = e.evaluate(inputs(charging: .charging, activity: ["automotive"], activityAt: -5), now: t0)
        let d = try #require(decision)
        #expect(d.snapshot.activityObservedAt == at(-5))
        #expect(d.snapshot.chargeStateObservedAt == t0)
        #expect(d.snapshot.drivingSource == "motion")
        let payload = ProfileChangedPayload(mode: "adaptive", from: nil, to: d.to.profile.rawValue, rule: d.rule.rawValue, reason: d.reason, inputs: d.snapshot)
        let json = try JSONSerialization.jsonObject(with: try TelemetryJSON.wireEncoder().encode(payload)) as? [String: Any]
        let snapshot = try #require(json?["inputs"] as? [String: Any])
        #expect(snapshot["activity_observed_at"] as? String == WireTime.format(at(-5)))
    }

    @Test func profilesMapToLocationSettings() {
        let low = LocationSettings.forProfile(.lowPower, backgroundAllowed: true)
        #expect(!low.standardUpdatesInBackground)
        #expect(low.significantChange && low.visits)
        let high = LocationSettings.forProfile(.highAccuracy, activity: .automotive, backgroundAllowed: true)
        #expect(high.accuracy == .best)
        #expect(high.distanceFilterM == 10)
        #expect(!high.pausesAutomatically)
        let foregroundOnly = LocationSettings.forProfile(.highAccuracy, backgroundAllowed: false)
        #expect(!foregroundOnly.standardUpdatesInBackground)
        #expect(!foregroundOnly.significantChange)
    }
}

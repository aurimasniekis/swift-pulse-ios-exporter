import Foundation

/// User-tunable adaptive rules. Every rule can be disabled; thresholds are editable in Settings.
public struct AdaptiveRuleSettings: Codable, Sendable, Equatable {
    public var thermalRule = true
    public var lowBatteryRule = true
    public var lowBatteryPercent: Double = 20
    public var lowPowerModeRule = true
    public var chargingDrivingRule = true
    public var drivingRule = true
    public var activeMotionRule = true
    public var stationaryRule = true
    public var stationaryAfterS: Double = 300
    /// Driving inferred from speed when motion activity is unavailable.
    public var speedFallback = true
    public var drivingSpeedMps: Double = 7
    public var drivingSpeedSustainS: Double = 60

    // Hysteresis.
    public var upgradeDwellS: Double = 30
    public var downgradeDwellS: Double = 120
    public var leaveDrivingDwellS: Double = 180
    public var minChangeIntervalS: Double = 60

    /// Inputs older than these are ignored.
    public var maxActivityAgeS: Double = 600
    public var maxSpeedAgeS: Double = 120

    public init() {}
}

public struct ActivitySnapshot: Codable, Sendable, Equatable {
    /// Same vocabulary as `MotionActivityPayload.activities`.
    public var activities: Set<String>
    public var confidence: String

    public init(activities: Set<String>, confidence: String) {
        self.activities = activities
        self.confidence = confidence
    }

    var confidenceAtLeastMedium: Bool { confidence == "medium" || confidence == "high" }
    public var isAutomotive: Bool { activities.contains("automotive") && confidenceAtLeastMedium }
    public var isActiveMotion: Bool {
        confidenceAtLeastMedium && !activities.isDisjoint(with: ["walking", "running", "cycling"])
            && !activities.contains("automotive")
    }
}

public struct SpeedSample: Codable, Sendable, Equatable {
    public var speedMps: Double
    public var speedAccuracyMps: Double?

    public init(speedMps: Double, speedAccuracyMps: Double?) {
        self.speedMps = speedMps
        self.speedAccuracyMps = speedAccuracyMps
    }
}

/// Everything the adaptive policy looks at. Each input carries its own observation time.
public struct PolicyInputs: Sendable, Equatable {
    public var chargeState: Observed<ChargeState>?
    public var batteryPercent: Observed<Double>?
    public var lowPowerMode: Bool
    public var thermal: ThermalLevel
    public var motionAvailable: Bool
    public var activity: Observed<ActivitySnapshot>?
    public var speed: Observed<SpeedSample>?
    /// Start of the current stationary period (from motion `stationary` or no movement), if any.
    public var stationarySince: Date?
    /// A visit arrival was reported and no departure yet.
    public var visitOpen: Bool

    public init(
        chargeState: Observed<ChargeState>? = nil, batteryPercent: Observed<Double>? = nil, lowPowerMode: Bool = false,
        thermal: ThermalLevel = .nominal, motionAvailable: Bool = true, activity: Observed<ActivitySnapshot>? = nil,
        speed: Observed<SpeedSample>? = nil, stationarySince: Date? = nil, visitOpen: Bool = false
    ) {
        self.chargeState = chargeState
        self.batteryPercent = batteryPercent
        self.lowPowerMode = lowPowerMode
        self.thermal = thermal
        self.motionAvailable = motionAvailable
        self.activity = activity
        self.speed = speed
        self.stationarySince = stationarySince
        self.visitOpen = visitOpen
    }

    public var isCharging: Bool { chargeState?.value.isExternallyPowered ?? false }
}

/// Serializable copy of the inputs, recorded with each profile change for transparency.
public struct PolicyInputsSnapshot: Codable, Sendable, Equatable {
    public var chargeState: String?
    public var chargeStateObservedAt: Date?
    public var batteryPercent: Double?
    public var batteryObservedAt: Date?
    public var lowPowerMode: Bool
    public var thermalState: String
    public var motionAvailable: Bool
    public var activities: [String]?
    public var activityConfidence: String?
    public var activityObservedAt: Date?
    public var speedMps: Double?
    public var speedObservedAt: Date?
    public var stationarySince: Date?
    public var visitOpen: Bool
    /// `motion`, `speed` or nil — how driving was detected.
    public var drivingSource: String?

    public init(_ inputs: PolicyInputs, drivingSource: String?) {
        chargeState = inputs.chargeState?.value.rawValue
        chargeStateObservedAt = inputs.chargeState?.observedAt
        batteryPercent = inputs.batteryPercent?.value
        batteryObservedAt = inputs.batteryPercent?.observedAt
        lowPowerMode = inputs.lowPowerMode
        thermalState = inputs.thermal.rawValue
        motionAvailable = inputs.motionAvailable
        activities = inputs.activity.map { $0.value.activities.sorted() }
        activityConfidence = inputs.activity?.value.confidence
        activityObservedAt = inputs.activity?.observedAt
        speedMps = inputs.speed?.value.speedMps
        speedObservedAt = inputs.speed?.observedAt
        stationarySince = inputs.stationarySince
        visitOpen = inputs.visitOpen
        self.drivingSource = drivingSource
    }
}

public enum AdaptiveRule: String, Codable, Sendable {
    case initial, thermal, lowBattery = "low_battery", lowPowerMode = "low_power_mode"
    case chargingDriving = "charging_driving", driving, activeMotion = "active_motion", stationary
    case fallback = "default"

    /// Safety rules apply immediately, bypassing dwell and rate limit.
    var isImmediate: Bool { self == .thermal || self == .lowBattery || self == .lowPowerMode }
}

public struct EffectiveProfile: Codable, Sendable, Equatable {
    public var profile: TrackingProfile
    public var activityHint: MovementActivityHint

    public init(_ profile: TrackingProfile, activityHint: MovementActivityHint = .other) {
        self.profile = profile
        self.activityHint = activityHint
    }
}

public struct ProfileDecision: Sendable, Equatable {
    public var from: EffectiveProfile?
    public var to: EffectiveProfile
    public var rule: AdaptiveRule
    public var reason: String
    public var snapshot: PolicyInputsSnapshot
    public var decidedAt: Date
}

/// Pure adaptive policy with hysteresis. Feed it input snapshots whenever an input changes (and periodically while
/// a candidate change is pending); it returns a decision only when the effective profile should change.
///
/// Inputs only change while iOS lets the app run, so the policy cannot react faster than the OS wakes the app.
public struct AdaptiveProfileEngine: Sendable {
    public private(set) var current: EffectiveProfile?
    public private(set) var lastChangeAt: Date?
    private var candidate: (profile: EffectiveProfile, rule: AdaptiveRule, since: Date)?
    private var fastSince: Date?
    public var settings: AdaptiveRuleSettings

    public init(settings: AdaptiveRuleSettings = AdaptiveRuleSettings(), current: EffectiveProfile? = nil) {
        self.settings = settings
        self.current = current
    }

    /// When a pending candidate would be applied if inputs stay the same, so callers can schedule a re-evaluation.
    public var pendingChangeDue: Date? {
        guard let candidate else { return nil }
        let dwell = requiredDwell(to: candidate.profile)
        var due = candidate.since.addingTimeInterval(dwell)
        if let lastChangeAt {
            due = max(due, lastChangeAt.addingTimeInterval(settings.minChangeIntervalS))
        }
        return due
    }

    public mutating func evaluate(_ inputs: PolicyInputs, now: Date) -> ProfileDecision? {
        let (desired, rule, reason, drivingSource) = desiredProfile(inputs, now: now)
        let snapshot = PolicyInputsSnapshot(inputs, drivingSource: drivingSource)

        guard let current else {
            return apply(desired, rule: .initial, reason: "Initial profile: \(reason)", snapshot: snapshot, now: now)
        }
        if desired == current {
            candidate = nil
            return nil
        }
        if rule.isImmediate {
            return apply(desired, rule: rule, reason: reason, snapshot: snapshot, now: now)
        }
        if candidate?.profile != desired {
            candidate = (desired, rule, now)
        }
        guard let candidate, now.timeIntervalSince(candidate.since) >= requiredDwell(to: desired) else { return nil }
        if let lastChangeAt, now.timeIntervalSince(lastChangeAt) < settings.minChangeIntervalS { return nil }
        return apply(desired, rule: rule, reason: reason, snapshot: snapshot, now: now)
    }

    private mutating func apply(
        _ profile: EffectiveProfile, rule: AdaptiveRule, reason: String, snapshot: PolicyInputsSnapshot, now: Date
    ) -> ProfileDecision {
        let decision = ProfileDecision(
            from: current, to: profile, rule: rule, reason: reason, snapshot: snapshot, decidedAt: now)
        current = profile
        lastChangeAt = now
        candidate = nil
        return decision
    }

    private func requiredDwell(to desired: EffectiveProfile) -> TimeInterval {
        guard let current else { return 0 }
        if current.profile.isDriving && !desired.profile.isDriving { return settings.leaveDrivingDwellS }
        if desired.profile > current.profile { return settings.upgradeDwellS }
        if desired.profile < current.profile { return settings.downgradeDwellS }
        return settings.upgradeDwellS  // same power level, different activity hint
    }

    /// Rules in precedence order (see docs/BACKGROUND_AND_CAPABILITIES.md).
    private mutating func desiredProfile(
        _ inputs: PolicyInputs, now: Date
    ) -> (EffectiveProfile, AdaptiveRule, String, String?) {
        let s = settings
        let charging = inputs.isCharging
        let driving = drivingSource(inputs, now: now)

        if s.thermalRule && inputs.thermal >= .serious {
            return (EffectiveProfile(.lowPower), .thermal, "Thermal state is \(inputs.thermal.rawValue)", driving)
        }
        if s.lowBatteryRule, !charging, let battery = inputs.batteryPercent, battery.value <= s.lowBatteryPercent {
            return (
                EffectiveProfile(.lowPower), .lowBattery, "Battery at \(Int(battery.value)) % and not charging", driving
            )
        }
        if s.lowPowerModeRule && inputs.lowPowerMode && !charging {
            return (EffectiveProfile(.lowPower), .lowPowerMode, "Low Power Mode is on", driving)
        }
        if let driving {
            let how = driving == "speed" ? "driving (inferred from speed)" : "driving"
            if s.chargingDrivingRule && charging {
                return (EffectiveProfile(.highAccuracy, activityHint: .automotive), .chargingDriving, "Charging + \(how)", driving)
            }
            if s.drivingRule {
                return (EffectiveProfile(.drivingBalanced, activityHint: .automotive), .driving, how.capitalizedFirst, driving)
            }
        }
        if s.activeMotionRule, let activity = freshActivity(inputs, now: now), activity.isActiveMotion {
            let what = activity.activities.intersection(["walking", "running", "cycling"]).sorted().joined(separator: "/")
            return (EffectiveProfile(.balanced, activityHint: .fitness), .activeMotion, what.capitalizedFirst, nil)
        }
        if s.stationaryRule {
            if inputs.visitOpen {
                return (EffectiveProfile(.lowPower), .stationary, "At a visit", nil)
            }
            if let since = inputs.stationarySince, now.timeIntervalSince(since) >= s.stationaryAfterS {
                let minutes = Int(now.timeIntervalSince(since) / 60)
                return (EffectiveProfile(.lowPower), .stationary, "Stationary for \(minutes) min", nil)
            }
        }
        return (EffectiveProfile(.balanced), .fallback, "No specific condition", nil)
    }

    private func freshActivity(_ inputs: PolicyInputs, now: Date) -> ActivitySnapshot? {
        guard let a = inputs.activity, a.isFresh(at: now, maxAge: settings.maxActivityAgeS) else { return nil }
        return a.value
    }

    /// `motion` when activity says automotive, `speed` when inferred from sustained speed, nil otherwise.
    private mutating func drivingSource(_ inputs: PolicyInputs, now: Date) -> String? {
        if let activity = freshActivity(inputs, now: now) {
            fastSince = nil
            return activity.isAutomotive ? "motion" : nil
        }
        // No fresh motion data (unsupported, denied or stale): fall back to sustained speed.
        guard settings.speedFallback, let speed = inputs.speed,
            speed.isFresh(at: now, maxAge: settings.maxSpeedAgeS),
            speed.value.speedMps >= settings.drivingSpeedMps,
            (speed.value.speedAccuracyMps ?? .infinity) <= max(3, speed.value.speedMps * 0.3)
        else {
            fastSince = nil
            return nil
        }
        let since = fastSince ?? speed.observedAt
        fastSince = since
        return now.timeIntervalSince(since) >= settings.drivingSpeedSustainS ? "speed" : nil
    }
}

extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}

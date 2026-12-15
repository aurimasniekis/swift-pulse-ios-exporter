import Foundation

/// How a day's samples are reduced to one value.
public enum HealthStatistic: String, Sendable, CaseIterable {
    case sum, average, minimum, maximum, mostRecent
}

public enum HealthMetricCategory: String, Sendable, CaseIterable {
    case activity, heart, respiratory, sleep, body, mobility, environment

    public var title: String {
        switch self {
        case .activity: "Activity"
        case .heart: "Heart"
        case .respiratory: "Respiratory"
        case .sleep: "Sleep"
        case .body: "Body measurements"
        case .mobility: "Mobility"
        case .environment: "Hearing and daylight"
        }
    }
}

/// A selectable piece of Health data for `health.daily_summary`. Raw values are stored in settings; wire keys are
/// documented in docs/EVENT_SCHEMA.md and never renamed.
public enum HealthMetric: String, Sendable, CaseIterable, Identifiable {
    // Activity
    case steps, distanceWalkingRunning, distanceCycling, distanceSwimming, flightsClimbed, activeEnergy, restingEnergy
    case exerciseTime, standTime, timeInDaylight
    // Heart
    case heartRate, restingHeartRate, walkingHeartRate, heartRateVariability, heartRateRecovery
    // Respiratory
    case respiratoryRate, oxygenSaturation, vo2Max
    // Sleep
    case sleep, wristTemperature
    // Body
    case bodyMass, bodyMassIndex, bodyFatPercentage, leanBodyMass
    // Mobility
    case walkingSpeed, walkingStepLength, walkingAsymmetry, walkingDoubleSupport, stairAscentSpeed, stairDescentSpeed
    // Hearing
    case environmentalAudioExposure, headphoneAudioExposure

    public var id: String { rawValue }

    public var category: HealthMetricCategory {
        switch self {
        case .steps, .distanceWalkingRunning, .distanceCycling, .distanceSwimming, .flightsClimbed, .activeEnergy,
            .restingEnergy, .exerciseTime, .standTime:
            .activity
        case .heartRate, .restingHeartRate, .walkingHeartRate, .heartRateVariability, .heartRateRecovery: .heart
        case .respiratoryRate, .oxygenSaturation, .vo2Max: .respiratory
        case .sleep, .wristTemperature: .sleep
        case .bodyMass, .bodyMassIndex, .bodyFatPercentage, .leanBodyMass: .body
        case .walkingSpeed, .walkingStepLength, .walkingAsymmetry, .walkingDoubleSupport, .stairAscentSpeed,
            .stairDescentSpeed:
            .mobility
        case .environmentalAudioExposure, .headphoneAudioExposure, .timeInDaylight: .environment
        }
    }

    public var title: String {
        switch self {
        case .steps: "Steps"
        case .distanceWalkingRunning: "Walking + running distance"
        case .distanceCycling: "Cycling distance"
        case .distanceSwimming: "Swimming distance"
        case .flightsClimbed: "Flights climbed"
        case .activeEnergy: "Active energy"
        case .restingEnergy: "Resting energy"
        case .exerciseTime: "Exercise minutes"
        case .standTime: "Stand minutes"
        case .timeInDaylight: "Time in daylight"
        case .heartRate: "Heart rate (avg, min, max)"
        case .restingHeartRate: "Resting heart rate"
        case .walkingHeartRate: "Walking heart rate average"
        case .heartRateVariability: "Heart rate variability"
        case .heartRateRecovery: "Cardio recovery"
        case .respiratoryRate: "Respiratory rate"
        case .oxygenSaturation: "Blood oxygen"
        case .vo2Max: "Cardio fitness (VO₂ max)"
        case .sleep: "Sleep and sleep stages"
        case .wristTemperature: "Sleeping wrist temperature"
        case .bodyMass: "Weight"
        case .bodyMassIndex: "Body mass index"
        case .bodyFatPercentage: "Body fat percentage"
        case .leanBodyMass: "Lean body mass"
        case .walkingSpeed: "Walking speed"
        case .walkingStepLength: "Walking step length"
        case .walkingAsymmetry: "Walking asymmetry"
        case .walkingDoubleSupport: "Double support time"
        case .stairAscentSpeed: "Stair speed: up"
        case .stairDescentSpeed: "Stair speed: down"
        case .environmentalAudioExposure: "Environmental sound levels"
        case .headphoneAudioExposure: "Headphone audio levels"
        }
    }

    /// The statistics read for the day and the wire key each one is sent under (unit in the key).
    /// Sleep is not a quantity: see `SleepAggregator` for its keys.
    public var fields: [(statistic: HealthStatistic, key: String)] {
        switch self {
        case .steps: [(.sum, "steps")]
        case .distanceWalkingRunning: [(.sum, "distance_walking_running_m")]
        case .distanceCycling: [(.sum, "distance_cycling_m")]
        case .distanceSwimming: [(.sum, "distance_swimming_m")]
        case .flightsClimbed: [(.sum, "flights_climbed")]
        case .activeEnergy: [(.sum, "active_energy_kcal")]
        case .restingEnergy: [(.sum, "resting_energy_kcal")]
        case .exerciseTime: [(.sum, "exercise_min")]
        case .standTime: [(.sum, "stand_min")]
        case .timeInDaylight: [(.sum, "time_in_daylight_min")]
        case .heartRate:
            [(.average, "heart_rate_avg_bpm"), (.minimum, "heart_rate_min_bpm"), (.maximum, "heart_rate_max_bpm")]
        case .restingHeartRate: [(.average, "resting_heart_rate_bpm")]
        case .walkingHeartRate: [(.average, "walking_heart_rate_avg_bpm")]
        case .heartRateVariability:
            [(.average, "hrv_sdnn_avg_ms"), (.minimum, "hrv_sdnn_min_ms"), (.maximum, "hrv_sdnn_max_ms")]
        case .heartRateRecovery: [(.average, "heart_rate_recovery_1min_bpm")]
        case .respiratoryRate:
            [(.average, "respiratory_rate_avg_brpm"), (.minimum, "respiratory_rate_min_brpm"),
             (.maximum, "respiratory_rate_max_brpm")]
        case .oxygenSaturation: [(.average, "oxygen_saturation_avg_pct"), (.minimum, "oxygen_saturation_min_pct")]
        case .vo2Max: [(.mostRecent, "vo2_max_ml_kg_min")]
        case .sleep: []
        case .wristTemperature: [(.average, "sleeping_wrist_temperature_c")]
        case .bodyMass: [(.mostRecent, "body_mass_kg")]
        case .bodyMassIndex: [(.mostRecent, "body_mass_index")]
        case .bodyFatPercentage: [(.mostRecent, "body_fat_pct")]
        case .leanBodyMass: [(.mostRecent, "lean_body_mass_kg")]
        case .walkingSpeed: [(.average, "walking_speed_avg_m_s")]
        case .walkingStepLength: [(.average, "walking_step_length_avg_m")]
        case .walkingAsymmetry: [(.average, "walking_asymmetry_avg_pct")]
        case .walkingDoubleSupport: [(.average, "walking_double_support_avg_pct")]
        case .stairAscentSpeed: [(.average, "stair_ascent_speed_avg_m_s")]
        case .stairDescentSpeed: [(.average, "stair_descent_speed_avg_m_s")]
        case .environmentalAudioExposure:
            [(.average, "environmental_audio_avg_dba"), (.maximum, "environmental_audio_max_dba")]
        case .headphoneAudioExposure: [(.average, "headphone_audio_avg_dba"), (.maximum, "headphone_audio_max_dba")]
        }
    }

    /// Whether values are counts (sent as whole numbers).
    public var isCount: Bool { self == .steps || self == .flightsClimbed }

    /// The selection a new install starts with.
    public static let defaults: Set<HealthMetric> = [
        .steps, .distanceWalkingRunning, .distanceCycling, .flightsClimbed, .activeEnergy, .exerciseTime, .heartRate,
        .restingHeartRate, .walkingHeartRate, .heartRateVariability,
    ]

    /// Every wire key this metric can produce.
    public var keys: [String] { self == .sleep ? SleepAggregator.keys : fields.map(\.key) }
}

/// A HealthKit sleep-analysis sample reduced to plain values.
public struct SleepSample: Sendable, Equatable {
    public enum Stage: Sendable, Equatable { case inBed, awake, asleepUnspecified, asleepCore, asleepDeep, asleepREM }
    public var start: Date
    public var end: Date
    public var stage: Stage

    public init(start: Date, end: Date, stage: Stage) {
        self.start = start
        self.end = end
        self.stage = stage
    }
}

/// Totals sleep for the night that ends on a day. Several sources (Apple Watch, iPhone, other apps) often record the
/// same night, so each total is the union of its intervals: overlapping records are never counted twice.
public enum SleepAggregator {
    public static let keys = ["sleep_asleep_min", "sleep_in_bed_min", "sleep_awake_min", "sleep_core_min",
                              "sleep_deep_min", "sleep_rem_min"]

    /// The window a day's sleep is read from: 18:00 the evening before until 18:00 on the day, so a night counts
    /// toward the morning it ends in, together with that day's naps.
    public static func window(for day: DateInterval, calendar: Calendar) -> DateInterval {
        let start = calendar.date(byAdding: .hour, value: -6, to: day.start) ?? day.start.addingTimeInterval(-6 * 3600)
        let end = calendar.date(byAdding: .hour, value: 18, to: day.start) ?? day.start.addingTimeInterval(18 * 3600)
        return DateInterval(start: start, end: max(start, end))
    }

    /// Minutes per key; keys whose stage has no samples are omitted.
    public static func minutes(_ samples: [SleepSample]) -> [String: Double] {
        func total(_ stages: Set<SleepSample.Stage>) -> Double? {
            let intervals = samples.filter { stages.contains($0.stage) && $0.end > $0.start }
                .map { ($0.start, $0.end) }.sorted { $0.0 < $1.0 }
            guard !intervals.isEmpty else { return nil }
            var seconds: TimeInterval = 0
            var current = intervals[0]
            for next in intervals.dropFirst() {
                if next.0 <= current.1 {
                    current.1 = max(current.1, next.1)
                } else {
                    seconds += current.1.timeIntervalSince(current.0)
                    current = next
                }
            }
            seconds += current.1.timeIntervalSince(current.0)
            return (seconds / 60).rounded()
        }
        var result: [String: Double] = [:]
        result["sleep_asleep_min"] = total([.asleepUnspecified, .asleepCore, .asleepDeep, .asleepREM])
        result["sleep_in_bed_min"] = total([.inBed])
        result["sleep_awake_min"] = total([.awake])
        result["sleep_core_min"] = total([.asleepCore])
        result["sleep_deep_min"] = total([.asleepDeep])
        result["sleep_rem_min"] = total([.asleepREM])
        return result
    }
}

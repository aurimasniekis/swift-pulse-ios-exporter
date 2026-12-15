import Foundation

/// How a day's samples are reduced to one value.
public enum HealthStatistic: String, Sendable, CaseIterable {
    case sum, average, minimum, maximum
}

/// Groups in the picker, in display order.
public enum HealthSection: String, Sendable, CaseIterable {
    case activity, heart, sleep, respiratory, vitalSigns, body, mobility, nutrition, hearing, mindfulness
    case reproductiveHealth, symptoms, other

    public var title: String {
        switch self {
        case .activity: "Activity"
        case .heart: "Heart"
        case .sleep: "Sleep"
        case .respiratory: "Respiratory"
        case .vitalSigns: "Vital signs"
        case .body: "Body measurements"
        case .mobility: "Mobility"
        case .nutrition: "Nutrition"
        case .hearing: "Hearing"
        case .mindfulness: "Mindfulness"
        case .reproductiveHealth: "Reproductive health"
        case .symptoms: "Symptoms"
        case .other: "Other"
        }
    }
}

/// One selectable kind of Health data. The catalog is generated from the SDK's HealthKit headers
/// (scripts/generate-health-catalog.py); `identifier` is the HealthKit type identifier, which settings store.
/// Wire keys are derived from the type's name and never change.
public struct HealthDataType: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// `unit` is a HealthKit unit string; `cumulative` types are summed, others give avg/min/max.
        case quantity(unit: String, keyUnit: String, cumulative: Bool)
        /// Count of samples and their total duration; symptoms also give the highest severity.
        case category(severity: Bool)
        case sleep
        case workouts
        case stateOfMind
    }

    public let identifier: String
    public let section: HealthSection
    public let title: String
    /// snake_case stem of the wire keys.
    public let key: String
    public let kind: Kind
    /// Read over `SleepAggregator.window` (18:00 the day before until 18:00) instead of the calendar day.
    public let sleepWindow: Bool
    public let isDefault: Bool

    public var id: String { identifier }

    /// Values for a quantity type are percentages HealthKit stores as fractions.
    public var isPercent: Bool {
        if case .quantity(let unit, _, _) = kind { unit == "%" } else { false }
    }

    /// Statistic → wire key, for quantity types.
    public var fields: [(statistic: HealthStatistic, key: String)] {
        guard case .quantity(_, let keyUnit, let cumulative) = kind else { return [] }
        let suffix = keyUnit.isEmpty ? "" : "_" + keyUnit
        if cumulative { return [(.sum, key + suffix)] }
        return [(.average, "\(key)_avg\(suffix)"), (.minimum, "\(key)_min\(suffix)"), (.maximum, "\(key)_max\(suffix)")]
    }

    /// Every wire key this type can produce.
    public var keys: [String] {
        switch kind {
        case .quantity: fields.map(\.key)
        case .category(let severity):
            ["\(key)_count", "\(key)_duration_min"] + (severity ? ["\(key)_max_severity"] : [])
        case .sleep: SleepAggregator.keys
        case .workouts: ["workouts_count", "workouts_duration_min", "workouts_active_energy_kcal", "workouts_distance_m"]
        case .stateOfMind:
            ["state_of_mind_count", "state_of_mind_valence_avg", "state_of_mind_valence_min", "state_of_mind_valence_max"]
        }
    }

    /// Whole-number values (counts).
    public var isCount: Bool {
        if case .quantity(let unit, _, true) = kind { return unit == "count" }
        return false
    }

    static func quantity(
        _ identifier: String, section: HealthSection, title: String, key: String, unit: String, keyUnit: String,
        cumulative: Bool, sleepWindow: Bool = false, isDefault: Bool = false
    ) -> HealthDataType {
        HealthDataType(
            identifier: identifier, section: section, title: title, key: key,
            kind: .quantity(unit: unit, keyUnit: keyUnit, cumulative: cumulative), sleepWindow: sleepWindow,
            isDefault: isDefault)
    }

    static func category(
        _ identifier: String, section: HealthSection, title: String, key: String, severity: Bool,
        sleepWindow: Bool = false, isDefault: Bool = false
    ) -> HealthDataType {
        HealthDataType(
            identifier: identifier, section: section, title: title, key: key, kind: .category(severity: severity),
            sleepWindow: sleepWindow, isDefault: isDefault)
    }

    static func sleep(
        _ identifier: String, section: HealthSection, title: String, key: String, sleepWindow: Bool = true,
        isDefault: Bool = false
    ) -> HealthDataType {
        HealthDataType(
            identifier: identifier, section: section, title: title, key: key, kind: .sleep, sleepWindow: true,
            isDefault: isDefault)
    }
}

public enum HealthCatalog {
    /// Everything selectable: the generated HealthKit types plus workouts and State of Mind, which HealthKit models
    /// as their own sample types.
    public static let all: [HealthDataType] =
        [
            HealthDataType(
                identifier: "HKWorkoutTypeIdentifier", section: .activity, title: "Workouts", key: "workouts",
                kind: .workouts, sleepWindow: false, isDefault: false),
            HealthDataType(
                identifier: "HKDataTypeIdentifierStateOfMind", section: .mindfulness, title: "State of mind",
                key: "state_of_mind", kind: .stateOfMind, sleepWindow: false, isDefault: false),
        ] + generated

    public static let byIdentifier: [String: HealthDataType] = Dictionary(
        all.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })

    public static var defaults: Set<HealthDataType> { Set(all.filter(\.isDefault)) }

    public static func types(in section: HealthSection) -> [HealthDataType] {
        all.filter { $0.section == section }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

/// A HealthKit category sample reduced to plain values.
public struct CategorySample: Sendable, Equatable {
    public var start: Date
    public var end: Date
    /// HealthKit's raw value; for `HKCategoryValueSeverity`: 0 unspecified, 1 not present, 2 mild, 3 moderate,
    /// 4 severe.
    public var value: Int

    public init(start: Date, end: Date, value: Int) {
        self.start = start
        self.end = end
        self.value = value
    }
}

public enum CategoryAggregator {
    /// `<key>_count`; `<key>_duration_min` (merged, so overlapping records count once) when the samples have any
    /// duration; for symptoms `<key>_max_severity`: 0 not present or unspecified, 1 mild, 2 moderate, 3 severe.
    public static func values(_ samples: [CategorySample], type: HealthDataType) -> [String: Double] {
        guard !samples.isEmpty else { return [:] }
        var result: [String: Double] = ["\(type.key)_count": Double(samples.count)]
        let minutes = IntervalUnion.minutes(samples.map { ($0.start, $0.end) })
        if minutes > 0 { result["\(type.key)_duration_min"] = minutes }
        if case .category(severity: true) = type.kind {
            result["\(type.key)_max_severity"] = Double(samples.map { max(0, $0.value - 1) }.max() ?? 0)
        }
        return result
    }
}

enum IntervalUnion {
    /// Total minutes covered by the intervals, overlaps counted once, rounded to whole minutes.
    static func minutes(_ intervals: [(Date, Date)]) -> Double {
        let sorted = intervals.filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }
        guard var current = sorted.first else { return 0 }
        var seconds: TimeInterval = 0
        for next in sorted.dropFirst() {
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
            let intervals = samples.filter { stages.contains($0.stage) && $0.end > $0.start }.map { ($0.start, $0.end) }
            return intervals.isEmpty ? nil : IntervalUnion.minutes(intervals)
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

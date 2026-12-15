import Foundation
import HealthKit
import PulseExporterCore

/// Read-only HealthKit access for the daily summary. Statistics queries merge sources (iPhone, Apple Watch, other
/// apps) with the user's source priority, like the Health app.
@MainActor
final class HealthProvider {
    enum Failure: Error {
        /// HealthKit's store is encrypted while the device is locked; try again later.
        case locked
        case failed(String)

        var message: String {
            switch self {
            case .locked: "Health data is unavailable while the iPhone is locked; will retry."
            case .failed(let m): m
            }
        }
    }

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private let store = HKHealthStore()

    /// Shows the Health permission sheet for the selected metrics. HealthKit only asks about types not asked before,
    /// so adding metrics later shows the sheet again for just those.
    func requestAuthorization(for metrics: Set<HealthMetric>) async -> Bool {
        guard !metrics.isEmpty else { return true }
        do {
            try await store.requestAuthorization(toShare: [], read: Self.readTypes(metrics))
            return true
        } catch {
            return false
        }
    }

    /// Whether the permission sheet still needs to be shown. HealthKit never reveals whether reading was allowed.
    func needsAuthorizationRequest(for metrics: Set<HealthMetric>) async -> Bool {
        guard !metrics.isEmpty else { return false }
        return (try? await store.statusForAuthorizationRequest(toShare: [], read: Self.readTypes(metrics)))
            == .shouldRequest
    }

    func summary(
        for day: LocalDay, metrics: Set<HealthMetric>, calendar: Calendar
    ) async throws(Failure) -> [String: Double] {
        var values: [String: Double] = [:]
        let sleepWindow = SleepAggregator.window(for: day.interval, calendar: calendar)
        for metric in HealthMetric.allCases where metrics.contains(metric) {
            if metric == .sleep {
                values.merge(SleepAggregator.minutes(try await Self.sleepSamples(store, sleepWindow))) { $1 }
                continue
            }
            guard let spec = Self.spec(metric) else { continue }
            // Wrist temperature is measured during sleep, so it follows the sleep window.
            let interval = metric == .wristTemperature ? sleepWindow : day.interval
            let options = metric.fields.reduce(into: HKStatisticsOptions()) { $0.insert(Self.option($1.statistic)) }
            let stat = try await Self.statistic(store, spec.type, options, spec.unit, interval)
            for (statistic, key) in metric.fields {
                guard var value = stat[statistic] else { continue }
                value *= spec.scale
                values[key] = metric.isCount ? value.rounded() : (value * 100).rounded() / 100
            }
        }
        return values
    }

    // MARK: - Mapping

    private struct Spec {
        var type: HKQuantityTypeIdentifier
        var unit: HKUnit
        /// Multiplier applied to the value read (fractions → percent).
        var scale: Double = 1
    }

    private static func spec(_ metric: HealthMetric) -> Spec? {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let metersPerSecond = HKUnit.meter().unitDivided(by: .second())
        let kg = HKUnit.gramUnit(with: .kilo)
        return switch metric {
        case .steps: Spec(type: .stepCount, unit: .count())
        case .distanceWalkingRunning: Spec(type: .distanceWalkingRunning, unit: .meter())
        case .distanceCycling: Spec(type: .distanceCycling, unit: .meter())
        case .distanceSwimming: Spec(type: .distanceSwimming, unit: .meter())
        case .flightsClimbed: Spec(type: .flightsClimbed, unit: .count())
        case .activeEnergy: Spec(type: .activeEnergyBurned, unit: .kilocalorie())
        case .restingEnergy: Spec(type: .basalEnergyBurned, unit: .kilocalorie())
        case .exerciseTime: Spec(type: .appleExerciseTime, unit: .minute())
        case .standTime: Spec(type: .appleStandTime, unit: .minute())
        case .timeInDaylight: Spec(type: .timeInDaylight, unit: .minute())
        case .heartRate: Spec(type: .heartRate, unit: bpm)
        case .restingHeartRate: Spec(type: .restingHeartRate, unit: bpm)
        case .walkingHeartRate: Spec(type: .walkingHeartRateAverage, unit: bpm)
        case .heartRateVariability: Spec(type: .heartRateVariabilitySDNN, unit: .secondUnit(with: .milli))
        case .heartRateRecovery: Spec(type: .heartRateRecoveryOneMinute, unit: bpm)
        case .respiratoryRate: Spec(type: .respiratoryRate, unit: bpm)
        case .oxygenSaturation: Spec(type: .oxygenSaturation, unit: .percent(), scale: 100)
        case .vo2Max: Spec(type: .vo2Max, unit: HKUnit(from: "ml/kg*min"))
        case .wristTemperature: Spec(type: .appleSleepingWristTemperature, unit: .degreeCelsius())
        case .bodyMass: Spec(type: .bodyMass, unit: kg)
        case .bodyMassIndex: Spec(type: .bodyMassIndex, unit: .count())
        case .bodyFatPercentage: Spec(type: .bodyFatPercentage, unit: .percent(), scale: 100)
        case .leanBodyMass: Spec(type: .leanBodyMass, unit: kg)
        case .walkingSpeed: Spec(type: .walkingSpeed, unit: metersPerSecond)
        case .walkingStepLength: Spec(type: .walkingStepLength, unit: .meter())
        case .walkingAsymmetry: Spec(type: .walkingAsymmetryPercentage, unit: .percent(), scale: 100)
        case .walkingDoubleSupport: Spec(type: .walkingDoubleSupportPercentage, unit: .percent(), scale: 100)
        case .stairAscentSpeed: Spec(type: .stairAscentSpeed, unit: metersPerSecond)
        case .stairDescentSpeed: Spec(type: .stairDescentSpeed, unit: metersPerSecond)
        case .environmentalAudioExposure:
            Spec(type: .environmentalAudioExposure, unit: .decibelAWeightedSoundPressureLevel())
        case .headphoneAudioExposure: Spec(type: .headphoneAudioExposure, unit: .decibelAWeightedSoundPressureLevel())
        case .sleep: nil
        }
    }

    private static func readTypes(_ metrics: Set<HealthMetric>) -> Set<HKObjectType> {
        Set(metrics.map { metric -> HKObjectType in
            if let spec = spec(metric) { return HKQuantityType(spec.type) }
            return HKCategoryType(.sleepAnalysis)
        })
    }

    private static func option(_ statistic: HealthStatistic) -> HKStatisticsOptions {
        switch statistic {
        case .sum: .cumulativeSum
        case .average: .discreteAverage
        case .minimum: .discreteMin
        case .maximum: .discreteMax
        case .mostRecent: .mostRecent
        }
    }

    // MARK: - Queries

    /// One `HKStatisticsQuery`. HealthKit calls back on a background queue, so the handler is `@Sendable` and only
    /// plain values leave it.
    private nonisolated static func statistic(
        _ store: HKHealthStore, _ id: HKQuantityTypeIdentifier, _ options: HKStatisticsOptions, _ unit: HKUnit,
        _ interval: DateInterval
    ) async throws(Failure) -> [HealthStatistic: Double] {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: .strictStartDate)
        let result: Result<[HealthStatistic: Double], Failure> = await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: HKQuantityType(id), quantitySamplePredicate: predicate, options: options
            ) { @Sendable _, statistics, error in
                if let error {
                    continuation.resume(returning: Self.classify(error).map { _ in [:] })
                    return
                }
                var values: [HealthStatistic: Double] = [:]
                values[.sum] = statistics?.sumQuantity()?.doubleValue(for: unit)
                values[.average] = statistics?.averageQuantity()?.doubleValue(for: unit)
                values[.minimum] = statistics?.minimumQuantity()?.doubleValue(for: unit)
                values[.maximum] = statistics?.maximumQuantity()?.doubleValue(for: unit)
                values[.mostRecent] = statistics?.mostRecentQuantity()?.doubleValue(for: unit)
                continuation.resume(returning: .success(values))
            }
            store.execute(query)
        }
        return try result.get()
    }

    private nonisolated static func sleepSamples(
        _ store: HKHealthStore, _ window: DateInterval
    ) async throws(Failure) -> [SleepSample] {
        let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: .strictStartDate)
        let result: Result<[SleepSample], Failure> = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKCategoryType(.sleepAnalysis), predicate: predicate, limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { @Sendable _, samples, error in
                if let error {
                    continuation.resume(returning: Self.classify(error).map { _ in [] })
                    return
                }
                let mapped = (samples ?? []).compactMap { sample -> SleepSample? in
                    guard let sample = sample as? HKCategorySample,
                        let value = HKCategoryValueSleepAnalysis(rawValue: sample.value)
                    else { return nil }
                    let stage: SleepSample.Stage? =
                        switch value {
                        case .inBed: .inBed
                        case .awake: .awake
                        case .asleepUnspecified: .asleepUnspecified
                        case .asleepCore: .asleepCore
                        case .asleepDeep: .asleepDeep
                        case .asleepREM: .asleepREM
                        @unknown default: nil
                        }
                    return stage.map { SleepSample(start: sample.startDate, end: sample.endDate, stage: $0) }
                }
                continuation.resume(returning: .success(mapped))
            }
            store.execute(query)
        }
        return try result.get()
    }

    /// "No data" is an empty result, not a failure.
    private nonisolated static func classify(_ error: any Error) -> Result<Void, Failure> {
        if let error = error as? HKError {
            switch error.code {
            case .errorNoData: return .success(())
            case .errorDatabaseInaccessible: return .failure(.locked)
            default: break
            }
        }
        return .failure(.failed(error.localizedDescription))
    }
}

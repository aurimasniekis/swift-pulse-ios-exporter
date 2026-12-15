import Foundation
import HealthKit
import PulseExporterCore

/// Read-only HealthKit access for the daily summary. Any type in `HealthCatalog` can be read: quantity types through
/// statistics queries (which merge sources like the Health app), category types, sleep, workouts and State of Mind
/// through sample queries.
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

    /// Whether the running iOS version knows this type (the catalog comes from the SDK the app was built with).
    nonisolated static func isSupported(_ type: HealthDataType) -> Bool { objectType(type) != nil }

    /// Shows the Health permission sheet for the selected types. HealthKit only asks about types not asked before,
    /// so adding types later shows the sheet again for just those.
    func requestAuthorization(for types: Set<HealthDataType>) async -> Failure? {
        let objects = Self.readTypes(types)
        guard !objects.isEmpty else { return nil }
        do {
            try await store.requestAuthorization(toShare: [], read: objects)
            return nil
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Whether the permission sheet still needs to be shown. HealthKit never reveals whether reading was allowed.
    func needsAuthorizationRequest(for types: Set<HealthDataType>) async -> Bool {
        let objects = Self.readTypes(types)
        guard !objects.isEmpty else { return false }
        return (try? await store.statusForAuthorizationRequest(toShare: [], read: objects)) == .shouldRequest
    }

    /// Values for the day, keyed by wire key. Types without data on that day contribute nothing.
    func summary(
        for day: LocalDay, types: Set<HealthDataType>, calendar: Calendar
    ) async throws(Failure) -> [String: Double] {
        var values: [String: Double] = [:]
        let sleepWindow = SleepAggregator.window(for: day.interval, calendar: calendar)
        for type in types.sorted(by: { $0.identifier < $1.identifier }) {
            guard let object = Self.objectType(type) else { continue }
            let interval = type.sleepWindow ? sleepWindow : day.interval
            switch type.kind {
            case .quantity(let unitString, _, let cumulative):
                guard let quantityType = object as? HKQuantityType else { continue }
                let unit = HKUnit(from: unitString)  // validated against every catalog type, see HealthCatalogTests
                let options: HKStatisticsOptions = cumulative ? .cumulativeSum : [.discreteAverage, .discreteMin, .discreteMax]
                let stats = try await Self.statistics(store, quantityType, options, unit, interval)
                for (statistic, key) in type.fields {
                    guard let value = stats[statistic] else { continue }
                    values[key] = Self.tidy(type.isPercent ? value * 100 : value, count: type.isCount)
                }
            case .category:
                guard let categoryType = object as? HKCategoryType else { continue }
                let samples = try await Self.samples(store, categoryType, interval) { sample -> CategorySample? in
                    (sample as? HKCategorySample).map { CategorySample(start: $0.startDate, end: $0.endDate, value: $0.value) }
                }
                values.merge(CategoryAggregator.values(samples, type: type)) { $1 }
            case .sleep:
                guard let categoryType = object as? HKCategoryType else { continue }
                let samples = try await Self.samples(store, categoryType, interval, map: Self.sleepSample)
                values.merge(SleepAggregator.minutes(samples)) { $1 }
            case .workouts:
                let workouts = try await Self.samples(store, HKObjectType.workoutType(), interval) { sample -> Workout? in
                    guard let w = sample as? HKWorkout else { return nil }
                    return Workout(
                        duration: w.duration,
                        energyKcal: w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?
                            .doubleValue(for: .kilocalorie()),
                        distanceM: w.totalDistance?.doubleValue(for: .meter()))
                }
                guard !workouts.isEmpty else { continue }
                values["workouts_count"] = Double(workouts.count)
                values["workouts_duration_min"] = (workouts.map(\.duration).reduce(0, +) / 60).rounded()
                let energy = workouts.compactMap(\.energyKcal)
                if !energy.isEmpty { values["workouts_active_energy_kcal"] = Self.tidy(energy.reduce(0, +), count: false) }
                let distance = workouts.compactMap(\.distanceM)
                if !distance.isEmpty { values["workouts_distance_m"] = Self.tidy(distance.reduce(0, +), count: false) }
            case .stateOfMind:
                let valences = try await Self.samples(store, HKSampleType.stateOfMindType(), interval) {
                    ($0 as? HKStateOfMind)?.valence
                }
                guard !valences.isEmpty else { continue }
                values["state_of_mind_count"] = Double(valences.count)
                values["state_of_mind_valence_avg"] = Self.tidy(valences.reduce(0, +) / Double(valences.count), count: false)
                values["state_of_mind_valence_min"] = valences.min()
                values["state_of_mind_valence_max"] = valences.max()
            }
        }
        return values
    }

    // MARK: - Mapping

    private struct Workout: Sendable {
        var duration: TimeInterval
        var energyKcal: Double?
        var distanceM: Double?
    }

    private nonisolated static func objectType(_ type: HealthDataType) -> HKSampleType? {
        switch type.kind {
        case .quantity: HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: type.identifier))
        case .category, .sleep:
            HKObjectType.categoryType(forIdentifier: HKCategoryTypeIdentifier(rawValue: type.identifier))
        case .workouts: HKObjectType.workoutType()
        case .stateOfMind: HKSampleType.stateOfMindType()
        }
    }

    private static func readTypes(_ types: Set<HealthDataType>) -> Set<HKObjectType> {
        Set(types.compactMap { objectType($0) })
    }

    /// Counts as whole numbers; everything else to 6 significant digits (enough for micrograms of a vitamin and
    /// for kilometres of walking alike).
    private nonisolated static func tidy(_ value: Double, count: Bool) -> Double {
        if count { return value.rounded() }
        return Double(String(format: "%.6g", value)) ?? value
    }

    private nonisolated static func sleepSample(_ sample: HKSample) -> SleepSample? {
        guard let sample = sample as? HKCategorySample, let value = HKCategoryValueSleepAnalysis(rawValue: sample.value)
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

    // MARK: - Queries

    /// One `HKStatisticsQuery`. HealthKit calls back on a background queue, so the handler is `@Sendable` and only
    /// plain values leave it.
    private nonisolated static func statistics(
        _ store: HKHealthStore, _ type: HKQuantityType, _ options: HKStatisticsOptions, _ unit: HKUnit,
        _ interval: DateInterval
    ) async throws(Failure) -> [HealthStatistic: Double] {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: .strictStartDate)
        let result: Result<[HealthStatistic: Double], Failure> = await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate, options: options) {
                @Sendable _, statistics, error in
                if let error {
                    continuation.resume(returning: Self.classify(error).map { _ in [:] })
                    return
                }
                var values: [HealthStatistic: Double] = [:]
                values[.sum] = statistics?.sumQuantity()?.doubleValue(for: unit)
                values[.average] = statistics?.averageQuantity()?.doubleValue(for: unit)
                values[.minimum] = statistics?.minimumQuantity()?.doubleValue(for: unit)
                values[.maximum] = statistics?.maximumQuantity()?.doubleValue(for: unit)
                continuation.resume(returning: .success(values))
            }
            store.execute(query)
        }
        return try result.get()
    }

    /// All samples starting in the interval, reduced to plain values inside HealthKit's callback.
    private nonisolated static func samples<T: Sendable>(
        _ store: HKHealthStore, _ type: HKSampleType, _ interval: DateInterval,
        map: @escaping @Sendable (HKSample) -> T?
    ) async throws(Failure) -> [T] {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: .strictStartDate)
        let result: Result<[T], Failure> = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) {
                @Sendable _, samples, error in
                if let error {
                    continuation.resume(returning: Self.classify(error).map { _ in [] })
                    return
                }
                continuation.resume(returning: .success((samples ?? []).compactMap(map)))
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

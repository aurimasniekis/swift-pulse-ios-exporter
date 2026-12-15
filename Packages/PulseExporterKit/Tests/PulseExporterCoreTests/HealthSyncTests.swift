import Foundation
import Testing
@testable import PulseExporterCore

@Suite("Health daily sync")
struct HealthSyncTests {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Vilnius")!
        return c
    }()

    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    @Test func yesterdayIsDueOnlyAfterTheSettleDelay() {
        let early = HealthSyncPlanner.dueDays(lastSyncedKey: "2026-12-13", now: at(2026, 12, 15, 1, 30), calendar: calendar)
        #expect(early.map(\.key) == [])  // 14th ended 1.5 h ago: wait for watch data
        let later = HealthSyncPlanner.dueDays(lastSyncedKey: "2026-12-13", now: at(2026, 12, 15, 2, 0), calendar: calendar)
        #expect(later.map(\.key) == ["2026-12-14"])
        #expect(later[0].interval.start == at(2026, 12, 14, 0))
        #expect(later[0].interval.end == at(2026, 12, 15, 0))
    }

    @Test func alreadySyncedDaysAreNotRepeated() {
        #expect(HealthSyncPlanner.dueDays(lastSyncedKey: "2026-12-14", now: at(2026, 12, 15, 9), calendar: calendar).isEmpty)
    }

    @Test func firstSyncAndLongPausesBackfillAtMostSevenDaysOldestFirst() {
        let first = HealthSyncPlanner.dueDays(lastSyncedKey: nil, now: at(2026, 12, 15, 9), calendar: calendar)
        #expect(first.map(\.key) == ["2026-12-08", "2026-12-09", "2026-12-10", "2026-12-11", "2026-12-12", "2026-12-13", "2026-12-14"])
        let paused = HealthSyncPlanner.dueDays(lastSyncedKey: "2026-11-01", now: at(2026, 12, 15, 9), calendar: calendar)
        #expect(paused.count == 7)
        #expect(paused.first?.key == "2026-12-08")
    }

    @Test func dayLengthFollowsDaylightSavingChanges() {
        // 2026-03-29 is 23 hours long in Vilnius (clocks go forward).
        let days = HealthSyncPlanner.dueDays(lastSyncedKey: "2026-03-28", now: at(2026, 3, 30, 12), calendar: calendar)
        #expect(days.map(\.key) == ["2026-03-29"])
        #expect(days[0].interval.duration == 23 * 3600)
    }

    @Test func summaryEncodesMetricsWithUnitsInKeys() throws {
        let payload = HealthDailySummaryPayload(
            date: "2026-12-14", timeZone: "Europe/Vilnius", dayStart: at(2026, 12, 14, 0), dayEnd: at(2026, 12, 15, 0),
            metrics: ["steps": 8421, "distance_walking_running_m": 6120.5, "resting_heart_rate_bpm": 54,
                      "vo2_max_ml_kg_min": 41.25])
        let event = makeEvent(occurredAt: at(2026, 12, 15, 0), type: .healthDailySummary(payload))
        let body = String(decoding: try PulseEventAdapter.prepare(event, destination: testDestination).body, as: UTF8.self)
        #expect(body.contains(#""type":"health.daily_summary""#))
        #expect(body.contains(#""steps":8421"#))  // whole numbers are sent without ".0"
        #expect(body.contains(#""distance_walking_running_m":6120.5"#))
        #expect(body.contains(#""vo2_max_ml_kg_min":41.25"#))  // keys are not re-cased
        #expect(!body.contains("requested"))
        #expect(body.contains(#""source":"healthkit""#))
        #expect(!body.contains("resent"))
        #expect(try PulseEventAdapter.prepare(event, destination: testDestination).headers["Ce-Type"] == "iosexporter.health.daily_summary.v1")
        // Survives the queue's storage round trip.
        let stored = try event.encodedForStorage()
        #expect(try TelemetryEvent.decodeStored(stored).payload == event.payload)
    }

    @Test func catalogKeysAreUniqueSnakeCase() {
        let keys = HealthCatalog.all.flatMap(\.keys)
        #expect(keys.count > 300)
        #expect(Set(keys).count == keys.count)
        for key in keys {
            #expect(key.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "_" }, "\(key)")
        }
        #expect(Set(HealthCatalog.all.map(\.identifier)).count == HealthCatalog.all.count)
    }

    @Test func catalogDerivesKeysFromHealthKitUnits() throws {
        func type(_ id: String) throws -> HealthDataType { try #require(HealthCatalog.byIdentifier[id]) }
        #expect(try type("HKQuantityTypeIdentifierStepCount").keys == ["step_count"])
        #expect(try type("HKQuantityTypeIdentifierStepCount").isCount)
        #expect(try type("HKQuantityTypeIdentifierDistanceWalkingRunning").keys == ["distance_walking_running_m"])
        #expect(try type("HKQuantityTypeIdentifierHeartRate").keys
            == ["heart_rate_avg_per_min", "heart_rate_min_per_min", "heart_rate_max_per_min"])
        #expect(try type("HKQuantityTypeIdentifierVO2Max").keys.first == "vo2_max_avg_ml_kg_min")
        #expect(try type("HKQuantityTypeIdentifierOxygenSaturation").isPercent)
        #expect(try type("HKQuantityTypeIdentifierDietaryVitaminB12").keys == ["dietary_vitamin_b12_g"])
        #expect(try type("HKCategoryTypeIdentifierHeadache").keys
            == ["headache_count", "headache_duration_min", "headache_max_severity"])
        #expect(try type("HKCategoryTypeIdentifierMindfulSession").keys == ["mindful_session_count", "mindful_session_duration_min"])
        #expect(try type("HKCategoryTypeIdentifierSleepAnalysis").keys == SleepAggregator.keys)
        #expect(try type("HKQuantityTypeIdentifierAppleSleepingWristTemperature").sleepWindow)
        #expect(try type("HKQuantityTypeIdentifierAppleSleepingWristTemperature").section == .sleep)
        // Renamed constant: HealthKit's identifier string is still the old one; the key follows the new name.
        #expect(try type("HKCategoryTypeIdentifierAudioExposureEvent").key == "environmental_audio_exposure_event")
        #expect(HealthCatalog.all.filter { $0.key == "environmental_audio_exposure_event" }.count == 1)
        #expect(HealthCatalog.defaults.count == 11)
    }

    @Test func storedSelectionToleratesUnknownAndOutdatedIdentifiers() {
        var settings = AppSettings()
        #expect(settings.selectedHealthTypes == HealthCatalog.defaults)
        settings.healthMetrics = ["HKQuantityTypeIdentifierStepCount", "HKQuantityTypeIdentifierFromTheFuture"]
        #expect(settings.selectedHealthTypes.map(\.identifier) == ["HKQuantityTypeIdentifierStepCount"])
        settings.healthMetrics = ["steps", "sleep"]  // names from an earlier build
        #expect(settings.selectedHealthTypes == HealthCatalog.defaults)
        settings.healthMetrics = []
        #expect(settings.selectedHealthTypes.isEmpty)
    }

    @Test func categoriesCountMergeDurationAndReportSeverity() throws {
        let headache = try #require(HealthCatalog.byIdentifier["HKCategoryTypeIdentifierHeadache"])
        let t0 = at(2026, 12, 14, 9)
        let samples = [
            CategorySample(start: t0, end: t0.addingTimeInterval(3600), value: 3),  // moderate
            CategorySample(start: t0.addingTimeInterval(1800), end: t0.addingTimeInterval(5400), value: 2),  // mild, overlaps
        ]
        #expect(CategoryAggregator.values(samples, type: headache)
            == ["headache_count": 2, "headache_duration_min": 90, "headache_max_severity": 2])
        let handwashing = try #require(HealthCatalog.byIdentifier["HKCategoryTypeIdentifierHandwashingEvent"])
        let instant = [CategorySample(start: t0, end: t0, value: 0)]
        #expect(CategoryAggregator.values(instant, type: handwashing) == ["handwashing_event_count": 1])
        #expect(CategoryAggregator.values([], type: handwashing).isEmpty)
    }

    @Test func sleepMergesOverlappingSourcesAndSplitsStages() {
        let base = at(2026, 12, 14, 23)
        func s(_ fromMin: Double, _ toMin: Double, _ stage: SleepSample.Stage) -> SleepSample {
            SleepSample(start: base.addingTimeInterval(fromMin * 60), end: base.addingTimeInterval(toMin * 60), stage: stage)
        }
        let samples = [
            // Apple Watch stages
            s(0, 90, .asleepCore), s(90, 150, .asleepDeep), s(150, 160, .awake), s(160, 250, .asleepREM),
            s(250, 420, .asleepCore),
            // iPhone records the same night as unspecified sleep, overlapping the watch
            s(10, 400, .asleepUnspecified),
            s(-15, 430, .inBed),
            // afternoon nap
            s(900, 930, .asleepUnspecified),
        ]
        let m = SleepAggregator.minutes(samples)
        #expect(m["sleep_asleep_min"] == 450.0)  // 0–420 (the iPhone record covers the watch's awake gap) + 30 min nap
        #expect(m["sleep_in_bed_min"] == 445)
        #expect(m["sleep_awake_min"] == 10)
        #expect(m["sleep_core_min"] == 260)
        #expect(m["sleep_deep_min"] == 60)
        #expect(m["sleep_rem_min"] == 90)
        #expect(SleepAggregator.minutes([]).isEmpty)
    }

    @Test func sleepWindowRunsFromSixPmToSixPm() {
        let day = DateInterval(start: at(2026, 12, 14, 0), end: at(2026, 12, 15, 0))
        let w = SleepAggregator.window(for: day, calendar: calendar)
        #expect(w.start == at(2026, 12, 13, 18))
        #expect(w.end == at(2026, 12, 14, 18))
    }

    @Test func pedometerCarriesTodayTotals() throws {
        let payload = PedometerPayload(
            intervalStart: at(2026, 12, 15, 9), intervalEnd: at(2026, 12, 15, 9, 15), steps: 120, distanceM: 90,
            floorsAscended: 0, floorsDescended: 0, dayStart: at(2026, 12, 15, 0), stepsToday: 4310, distanceTodayM: 3100.2)
        let event = makeEvent(occurredAt: at(2026, 12, 15, 9, 15), type: .motionPedometer(payload))
        let body = String(decoding: try PulseEventAdapter.prepare(event, destination: testDestination).body, as: UTF8.self)
        #expect(body.contains(#""steps_today":4310"#))
        #expect(body.contains(#""distance_today_m":3100.2"#))
        #expect(body.contains(#""day_start":"2026-12-14T22:00:00.000000Z""#))
    }
}

import Foundation
import PulseExporterCore

/// Daily Health summary: one `health.daily_summary` per finished local day, read from HealthKit.
extension AppModel {
    static let healthLastSyncedKey = "health.lastSyncedDay"

    var healthLastSyncedDay: String? { UserDefaults.standard.string(forKey: Self.healthLastSyncedKey) }

    /// Turning the summary on shows the Health permission sheet (first time only) and syncs due days right away.
    func setHealthDailySummary(enabled: Bool) async {
        update { $0.healthDailySummaryEnabled = enabled }
        guard enabled, HealthProvider.isAvailable else {
            refreshCapabilities()
            return
        }
        await requestHealthAuthorization()
        await syncHealthIfDue()
    }

    func setHealthTypes(_ types: [HealthDataType], selected: Bool) {
        update { s in
            var set = s.selectedHealthTypes
            if selected { set.formUnion(types) } else { set.subtract(types) }
            s.selectedHealthTypes = set
        }
    }

    /// Asks only about metrics not asked about before (HealthKit shows nothing when there are none).
    func requestHealthAuthorization() async {
        guard HealthProvider.isAvailable else { return }
        if let failure = await health.requestAuthorization(for: settings.selectedHealthTypes) {
            healthStatus = "Health access request failed: \(failure.message)"
        }
        await refreshHealthAuthorization()
    }

    func refreshHealthAuthorization() async {
        guard HealthProvider.isAvailable else { return }
        healthNeedsAuthorization = await health.needsAuthorizationRequest(for: settings.selectedHealthTypes)
        refreshCapabilities()
    }

    /// Records summaries for every due day (oldest first, at most 7 back). Stops at the first failure (for example
    /// Health data being locked) and retries on the next opportunity; a day is marked done only once its event is
    /// stored. With `resend`, the last 7 finished days are sent again even if already sent (after changing the
    /// selection), marked `resent`.
    func syncHealthIfDue(resend: Bool = false) async {
        guard settings.collectionEnabled, settings.healthDailySummaryEnabled, HealthProvider.isAvailable,
            !healthSyncInFlight
        else { return }
        healthSyncInFlight = true
        defer { healthSyncInFlight = false }
        let types = settings.selectedHealthTypes.filter(HealthProvider.isSupported)
        guard !types.isEmpty else {
            healthStatus = "Choose at least one kind of Health data."
            return
        }
        if healthNeedsAuthorization { await refreshHealthAuthorization() }
        guard !healthNeedsAuthorization else {
            healthStatus = "Allow Health access to send daily summaries."
            return
        }
        let calendar = Calendar.current
        let lastSynced = healthLastSyncedDay
        let days = HealthSyncPlanner.dueDays(lastSyncedKey: resend ? nil : lastSynced, now: Date(), calendar: calendar)
        if days.isEmpty, resend { healthStatus = "No finished days to send yet." }
        for day in days {
            let values: [String: Double]
            do {
                values = try await health.summary(for: day, types: types, calendar: calendar)
            } catch {
                healthStatus = error.message
                return
            }
            let alreadySent = lastSynced.map { day.key <= $0 } ?? false
            let payload = HealthDailySummaryPayload(
                date: day.key, timeZone: calendar.timeZone.identifier, dayStart: day.interval.start,
                dayEnd: day.interval.end, metrics: values,
                resent: alreadySent ? true : nil,
                unavailable: values.isEmpty ? ["metrics": "no_samples_or_read_not_allowed"] : nil)
            switch await record(.healthDailySummary(payload), occurredAt: day.interval.end) {
            case .stored, .buffered:
                if !alreadySent { UserDefaults.standard.set(day.key, forKey: Self.healthLastSyncedKey) }
                healthStatus =
                    values.isEmpty
                    ? "\(day.key): no Health data (or reading not allowed)"
                    : "Sent \(day.key) (\(values.count) values)"
            case .refused(let error):
                healthStatus = "Not recorded: \(error.userMessage)"
                return
            }
        }
    }
}

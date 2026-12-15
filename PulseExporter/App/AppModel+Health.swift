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

    func setHealthMetric(_ metric: HealthMetric, selected: Bool) {
        update { s in
            var set = s.selectedHealthMetrics
            if selected { set.insert(metric) } else { set.remove(metric) }
            s.selectedHealthMetrics = set
        }
    }

    func setHealthMetrics(_ metrics: [HealthMetric], selected: Bool) {
        update { s in
            var set = s.selectedHealthMetrics
            if selected { set.formUnion(metrics) } else { set.subtract(metrics) }
            s.selectedHealthMetrics = set
        }
    }

    /// Asks only about metrics not asked about before (HealthKit shows nothing when there are none).
    func requestHealthAuthorization() async {
        guard HealthProvider.isAvailable else { return }
        _ = await health.requestAuthorization(for: settings.selectedHealthMetrics)
        await refreshHealthAuthorization()
    }

    func refreshHealthAuthorization() async {
        guard HealthProvider.isAvailable else { return }
        healthNeedsAuthorization = await health.needsAuthorizationRequest(for: settings.selectedHealthMetrics)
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
        let metrics = settings.selectedHealthMetrics
        guard !metrics.isEmpty else {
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
                values = try await health.summary(for: day, metrics: metrics, calendar: calendar)
            } catch {
                healthStatus = error.message
                return
            }
            let alreadySent = lastSynced.map { day.key <= $0 } ?? false
            let payload = HealthDailySummaryPayload(
                date: day.key, timeZone: calendar.timeZone.identifier, dayStart: day.interval.start,
                dayEnd: day.interval.end, metrics: values, requested: metrics.map(\.rawValue).sorted(),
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

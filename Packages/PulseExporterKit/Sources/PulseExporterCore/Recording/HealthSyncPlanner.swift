import Foundation

/// One local calendar day.
public struct LocalDay: Sendable, Equatable {
    /// `yyyy-MM-dd` in the calendar's time zone; sorts chronologically as a string.
    public var key: String
    public var interval: DateInterval
}

/// Decides which finished days still need a `health.daily_summary`.
///
/// - A day is due once it has ended and `settleDelay` has passed (Apple Watch data can reach the phone late).
/// - Days after `lastSyncedKey` are due, oldest first, but at most `maxBackfillDays` back: nothing older is ever
///   back-filled, which also bounds the first sync.
/// - Keys are compared as strings, so a time-zone change never re-sends or skips a calendar date.
public enum HealthSyncPlanner {
    public static let settleDelay: TimeInterval = 2 * 3600
    public static let maxBackfillDays = 7

    public static func dueDays(
        lastSyncedKey: String?, now: Date, calendar: Calendar, settleDelay: TimeInterval = settleDelay,
        maxBackfillDays: Int = maxBackfillDays
    ) -> [LocalDay] {
        // The most recent day whose end (next midnight) is at least `settleDelay` ago.
        let latestStart = calendar.startOfDay(for: now.addingTimeInterval(-settleDelay))
        guard let latest = calendar.date(byAdding: .day, value: -1, to: latestStart) else { return [] }
        var days: [LocalDay] = []
        for offset in stride(from: maxBackfillDays - 1, through: 0, by: -1) {
            guard let start = calendar.date(byAdding: .day, value: -offset, to: latest),
                let end = calendar.date(byAdding: .day, value: 1, to: start)
            else { continue }
            let key = dayKey(start, calendar: calendar)
            if let lastSyncedKey, key <= lastSyncedKey { continue }
            days.append(LocalDay(key: key, interval: DateInterval(start: start, end: end)))
        }
        return days
    }

    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

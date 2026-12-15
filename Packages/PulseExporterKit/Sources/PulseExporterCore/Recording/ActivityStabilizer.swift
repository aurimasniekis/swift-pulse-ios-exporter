import Foundation

/// One Core Motion classification, as plain values.
public struct ActivityObservation: Sendable, Equatable {
    public var activities: [String]
    public var confidence: String
    public var startDate: Date

    public init(activities: [String], confidence: String, startDate: Date) {
        self.activities = activities
        self.confidence = confidence
        self.startDate = startDate
    }

    /// The most specific activity in the set; empty when Core Motion reported no classification at all.
    public var primary: String? {
        Self.precedence.first { activities.contains($0) }
    }

    static let precedence = ["automotive", "cycling", "running", "walking", "stationary", "unknown"]
}

/// Turns Core Motion's raw activity stream into changes worth recording.
///
/// Core Motion re-reports its classification whenever its internal estimate moves, and on a device lying still it
/// alternates between "no classification" and "stationary, low confidence" several times a second. Recording each
/// callback floods the queue with noise. The stabilizer:
/// - ignores updates with no classification at all,
/// - records a change of primary activity only once it has held for `minimumDwell`
///   (`lowConfidenceDwell` while the confidence is low),
/// - never records a change of confidence alone.
public struct ActivityStabilizer: Sendable {
    public struct Configuration: Sendable, Equatable {
        public var minimumDwell: TimeInterval
        public var lowConfidenceDwell: TimeInterval

        public init(minimumDwell: TimeInterval = 20, lowConfidenceDwell: TimeInterval = 60) {
            self.minimumDwell = minimumDwell
            self.lowConfidenceDwell = lowConfidenceDwell
        }
    }

    public var configuration: Configuration
    /// The last accepted (recorded) activity.
    public private(set) var current: ActivityObservation?
    private var candidate: ActivityObservation?
    private var candidateSince: Date?

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    /// When the pending candidate becomes due if nothing else arrives; schedule a `confirmIfDue` call for it.
    public var pendingDue: Date? {
        guard let candidate, let candidateSince else { return nil }
        return candidateSince.addingTimeInterval(dwell(for: candidate))
    }

    /// Feeds one raw update. Returns an observation to record, if one became stable.
    public mutating func offer(_ observation: ActivityObservation, at now: Date) -> ActivityObservation? {
        guard let primary = observation.primary else { return confirmIfDue(at: now) }

        if primary == current?.primary {
            // Back to (or still) the accepted activity: any pending change was a flicker.
            candidate = nil
            candidateSince = nil
            return nil
        }
        if primary == candidate?.primary, let first = candidate {
            // Same candidate, possibly with a new confidence: keep when it started.
            candidate = ActivityObservation(
                activities: observation.activities, confidence: observation.confidence, startDate: first.startDate)
        } else {
            candidate = observation
            candidateSince = now
        }
        return confirmIfDue(at: now)
    }

    /// Accepts the pending candidate if it has held long enough.
    public mutating func confirmIfDue(at now: Date) -> ActivityObservation? {
        guard let candidate, let due = pendingDue, now >= due else { return nil }
        current = candidate
        self.candidate = nil
        candidateSince = nil
        return candidate
    }

    public mutating func reset() {
        current = nil
        candidate = nil
        candidateSince = nil
    }

    private func dwell(for observation: ActivityObservation) -> TimeInterval {
        observation.confidence == "low" ? configuration.lowConfidenceDwell : configuration.minimumDwell
    }
}

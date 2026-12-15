import Foundation
import Testing
@testable import PulseExporterCore

@Suite("Activity stabilizer")
struct ActivityStabilizerTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func obs(_ activities: [String], _ confidence: String = "high", at offset: TimeInterval = 0) -> ActivityObservation {
        ActivityObservation(activities: activities, confidence: confidence, startDate: t0.addingTimeInterval(offset))
    }

    @Test func flickerSeenOnDeviceProducesASingleEvent() {
        // Reproduces what an iPhone on a desk reported: empty ↔ stationary/low every 0.3–3 s, for a minute.
        var s = ActivityStabilizer()
        var recorded: [ActivityObservation] = []
        var t: TimeInterval = 0
        while t < 62 {
            if let r = s.offer(obs([], "high", at: t), at: t0.addingTimeInterval(t)) { recorded.append(r) }
            t += 0.6
            if let r = s.offer(obs(["stationary"], "low", at: t), at: t0.addingTimeInterval(t)) { recorded.append(r) }
            t += 0.9
        }
        #expect(recorded.count == 1)
        #expect(recorded.first?.activities == ["stationary"])
        // The recorded start is when the activity first appeared, not when it was confirmed.
        #expect(recorded.first?.startDate == t0.addingTimeInterval(0.6))
    }

    @Test func emptyClassificationsNeverRecord() {
        var s = ActivityStabilizer()
        for i in 0..<100 {
            #expect(s.offer(obs([], at: Double(i)), at: t0.addingTimeInterval(Double(i) * 10)) == nil)
        }
        #expect(s.pendingDue == nil)
    }

    @Test func changeIsRecordedOnlyAfterItHolds() {
        var s = ActivityStabilizer()
        #expect(s.offer(obs(["walking"]), at: t0) == nil)
        #expect(s.pendingDue == t0.addingTimeInterval(20))
        #expect(s.confirmIfDue(at: t0.addingTimeInterval(19)) == nil)
        let accepted = s.confirmIfDue(at: t0.addingTimeInterval(20))
        #expect(accepted?.activities == ["walking"])
        #expect(s.current?.primary == "walking")
    }

    @Test func briefInterruptionIsIgnored() {
        var s = ActivityStabilizer()
        _ = s.offer(obs(["automotive"]), at: t0)
        #expect(s.confirmIfDue(at: t0.addingTimeInterval(21))?.primary == "automotive")
        // Traffic light: stationary for 15 s, then driving again.
        #expect(s.offer(obs(["stationary"]), at: t0.addingTimeInterval(100)) == nil)
        #expect(s.offer(obs(["automotive"]), at: t0.addingTimeInterval(115)) == nil)
        #expect(s.pendingDue == nil)
        #expect(s.confirmIfDue(at: t0.addingTimeInterval(200)) == nil)
    }

    @Test func confidenceOnlyChangesAreNotRecorded() {
        var s = ActivityStabilizer()
        _ = s.offer(obs(["walking"], "high"), at: t0)
        _ = s.confirmIfDue(at: t0.addingTimeInterval(20))
        #expect(s.offer(obs(["walking"], "low"), at: t0.addingTimeInterval(30)) == nil)
        #expect(s.offer(obs(["walking"], "medium"), at: t0.addingTimeInterval(31)) == nil)
        #expect(s.pendingDue == nil)
    }

    @Test func lowConfidenceNeedsLongerAndUpgradeKeepsStart() {
        var s = ActivityStabilizer()
        _ = s.offer(obs(["cycling"], "low"), at: t0)
        #expect(s.pendingDue == t0.addingTimeInterval(60))
        #expect(s.confirmIfDue(at: t0.addingTimeInterval(30)) == nil)
        // Confidence rises: the shorter dwell applies, measured from when cycling first appeared.
        let accepted = s.offer(obs(["cycling"], "high", at: 25), at: t0.addingTimeInterval(25))
        #expect(accepted?.confidence == "high")
        #expect(accepted?.startDate == t0)
    }

    @Test func primaryUsesMostSpecificActivity() {
        #expect(obs(["stationary", "automotive"]).primary == "automotive")
        #expect(obs(["unknown", "walking"]).primary == "walking")
        #expect(obs([]).primary == nil)
    }
}

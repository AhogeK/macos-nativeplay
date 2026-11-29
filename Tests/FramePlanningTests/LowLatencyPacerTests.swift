import Testing
import FramePlanning

struct LowLatencyPacerTests {
    @Test func firstFrameCommits() {
        var pacer = LowLatencyPacer()
        #expect(pacer.decide(now: 100) == .commit)
    }

    @Test func normalSixtyHertzSpacingCommits() {
        var pacer = LowLatencyPacer()
        pacer.noteCommitted(100)
        #expect(pacer.decide(now: 100.0167) == .commit)
    }

    @Test func burstPairHoldsOneBeat() {
        var pacer = LowLatencyPacer()
        pacer.noteCommitted(100)
        let decision = pacer.decide(now: 100.001)
        #expect(decision == .hold(until: 100 + 1.0 / 120.0))
    }

    @Test func holdExpiresThenCommits() {
        var pacer = LowLatencyPacer()
        pacer.noteCommitted(100)
        guard case .hold(let until) = pacer.decide(now: 100.001) else {
            Issue.record("expected hold")
            return
        }
        #expect(pacer.decide(now: until) == .commit)
    }

    @Test func resetForgetsTheLastCommit() {
        var pacer = LowLatencyPacer()
        pacer.noteCommitted(100)
        pacer.reset()
        #expect(pacer.decide(now: 100.001) == .commit)
    }
}

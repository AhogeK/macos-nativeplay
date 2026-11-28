import Testing
@testable import FramePlanning

struct GenerationDeadlineGateTests {
    @Test func lateResultKeepsSessionBusyUntilCallback() {
        var gate = GenerationDeadlineGate()
        let started = gate.begin(1)
        let expired = gate.expire(1)
        let secondBlocked = !gate.begin(2)
        let finished = gate.finish(1)
        let reopened = gate.begin(2)
        #expect(started && expired && secondBlocked)
        #expect(finished == .none && gate.activeToken == 2)
        #expect(reopened)
    }

    @Test func callbackBeforeDeadlineEmitsGenerated() {
        var gate = GenerationDeadlineGate()
        let started = gate.begin(7)
        let outcome = gate.finish(7)
        let late = gate.expire(7)
        #expect(started && outcome == .generated && !late)
    }

    @Test func resetAndLostCallbackHaveDistinctOwnership() {
        var gate = GenerationDeadlineGate()
        let started = gate.begin(3)
        let invalidated = gate.invalidate(3)
        let blocked = !gate.begin(4)
        let lost = gate.lose(3)
        let reopened = gate.begin(4)
        #expect(started && invalidated && blocked)
        #expect(lost && reopened && gate.activeToken == 4)
    }
}

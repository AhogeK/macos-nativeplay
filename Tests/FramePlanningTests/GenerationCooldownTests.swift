import Testing
@testable import FramePlanning

struct GenerationCooldownTests {
    @Test func sparseLateResultsDoNotStopGeneration() {
        var policy = GenerationCooldown()
        let first = policy.markLate(0)
        policy.noteSuccess()
        policy.observeArrival(3, interval: 0.0167)
        let second = policy.markLate(3)
        policy.noteSuccess()
        #expect(!first && !second)
        #expect(policy.allowsGeneration(at: 6))
    }

    @Test func twoConsecutiveLateResultsStartCooldownAndRequireRecovery() {
        var policy = GenerationCooldown()
        let first = policy.markLate(0)
        let second = policy.markLate(0.025)
        #expect(!first && second)
        #expect(!policy.allowsGeneration(at: 0.5))
        policy.observeArrival(1.5, interval: 0.0167)
        #expect(!policy.allowsGeneration(at: 1.5))
        policy.observeArrival(1.54, interval: 0.0167)
        policy.observeArrival(1.56, interval: 0.0167)
        #expect(policy.allowsGeneration(at: 1.56))
    }

    @Test func threeLateResultsInsideTwoSecondsAlsoStartCooldown() {
        var policy = GenerationCooldown()
        let first = policy.markLate(0)
        policy.noteSuccess()
        policy.observeArrival(0.1, interval: 0.0167)
        let second = policy.markLate(0.6)
        policy.noteSuccess()
        policy.observeArrival(0.7, interval: 0.0167)
        let third = policy.markLate(1.2)
        #expect(!first && !second && third)
        #expect(!policy.allowsGeneration(at: 1.3))
    }
}

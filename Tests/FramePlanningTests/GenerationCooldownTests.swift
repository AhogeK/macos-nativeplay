import Testing
@testable import FramePlanning

struct GenerationCooldownTests {
    @Test func softLateResultsNeverStopGeneration() {
        var policy = GenerationCooldown()
        #expect(policy.allowsGeneration(at: 0.5))
        #expect(policy.allowsGeneration(at: 10.0))
    }

    @Test func hardFailureStartsShortCooldownAndRequiresRecovery() {
        var policy = GenerationCooldown()
        policy.hardFailure(at: 10, seconds: 2)
        #expect(!policy.allowsGeneration(at: 11))
        policy.observeArrival(12.0, interval: 0.0167)
        #expect(!policy.allowsGeneration(at: 12.0))
        policy.observeArrival(12.02, interval: 0.0167)
        policy.observeArrival(12.04, interval: 0.0167)
        #expect(policy.allowsGeneration(at: 12.04))
    }

    @Test func resetClearsCooldownImmediately() {
        var policy = GenerationCooldown()
        policy.hardFailure(at: 10, seconds: 2)
        policy.reset()
        #expect(policy.allowsGeneration(at: 10))
    }
}

import Testing
import FramePlanning

struct NativeDrainPolicyTests {
    @Test func nearLimitDrainsOnTheSecondConsecutivePresent() {
        let state = NativeDrainPolicy.State()
        let first = NativeDrainPolicy.update(state, backlogAfterPop: 3)
        #expect(!first.drain, "a single pair burst must not drain")
        #expect(first.state.nearLimitStreak == 1)

        let second = NativeDrainPolicy.update(first.state, backlogAfterPop: 2)
        #expect(second.drain, "two presents at the limit edge must shed one picture")
        #expect(second.state == NativeDrainPolicy.State(), "the streaks reset after a drain")
    }

    @Test func persistentOneFrameBacklogDrainsOnTheFourthPresent() {
        var state = NativeDrainPolicy.State()
        for i in 1...3 {
            let step = NativeDrainPolicy.update(state, backlogAfterPop: 1)
            #expect(!step.drain, "present \(i) of a one-frame backlog must not drain yet")
            state = step.state
        }
        let fourth = NativeDrainPolicy.update(state, backlogAfterPop: 1)
        #expect(fourth.drain, "~67 ms of a stuck extra frame must drain")
        #expect(fourth.state == NativeDrainPolicy.State())
    }

    @Test func aTransientPairBurstNeverDrains() {
        var state = NativeDrainPolicy.State()
        for _ in 0..<10 {
            let burst = NativeDrainPolicy.update(state, backlogAfterPop: 1)
            #expect(!burst.drain, "one-frame backlog for a single present is a normal pair burst")
            let empty = NativeDrainPolicy.update(burst.state, backlogAfterPop: 0)
            #expect(!empty.drain)
            state = empty.state
        }
        #expect(state == NativeDrainPolicy.State())
    }

    @Test func aDrainedQueueClearsBothStreaks() {
        let result = NativeDrainPolicy.update(
            NativeDrainPolicy.State(nearLimitStreak: 1, persistentStreak: 3), backlogAfterPop: 0)
        #expect(result.state == NativeDrainPolicy.State())
        #expect(!result.drain)
    }

    @Test func anEmptyBacklogNeverDrains() {
        #expect(NativeDrainPolicy.update(NativeDrainPolicy.State(), backlogAfterPop: 0)
            == (NativeDrainPolicy.State(), false))
    }
}

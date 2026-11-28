import Testing
import FramePlanning

struct NativeDrainPolicyTests {
    @Test func drainsOnTheThirdConsecutiveBacklogAndResetsTheStreak() {
        let streak = 0
        let first = NativeDrainPolicy.update(streak: streak, backlogAfterPop: 3)
        #expect(first.streak == 1)
        #expect(!first.drain)

        let second = NativeDrainPolicy.update(streak: first.streak, backlogAfterPop: 2)
        #expect(second.streak == 2)
        #expect(!second.drain)

        let third = NativeDrainPolicy.update(streak: second.streak, backlogAfterPop: 2)
        #expect(third.streak == 0, "the streak must reset after a drain")
        #expect(third.drain)

        // Hysteresis: at least three normal presents before the next drain, even if the queue
        // still holds two pictures.
        let afterDrain = NativeDrainPolicy.update(streak: third.streak, backlogAfterPop: 3)
        #expect(afterDrain.streak == 1)
        #expect(!afterDrain.drain)
        #expect(!NativeDrainPolicy.update(streak: afterDrain.streak, backlogAfterPop: 3).drain)
        #expect(NativeDrainPolicy.update(streak: 2, backlogAfterPop: 3).drain)
    }

    @Test func aDrainedQueueClearsTheStreak() {
        let result = NativeDrainPolicy.update(streak: 2, backlogAfterPop: 1)
        #expect(result.streak == 0)
        #expect(!result.drain)
    }

    @Test func emptyBacklogNeverDrains() {
        #expect(NativeDrainPolicy.update(streak: 0, backlogAfterPop: 0) == (0, false))
    }
}

import Testing
@testable import FramePlanning

struct FramePairSchedulerTests {
    @Test func callbackBeforeDeadlineEmitsPair() {
        var scheduler = FramePairScheduler()
        #expect(scheduler.begin(1) == .hold)
        #expect(scheduler.complete(1) == .emitPair)
        #expect(scheduler.complete(1) == .none)
    }

    @Test func deadlineReleasesRealThenDiscardsLateGenerated() {
        var scheduler = FramePairScheduler()
        #expect(scheduler.begin(2) == .hold)
        #expect(scheduler.expire(2) == .releaseReal)
        #expect(scheduler.expire(2) == .none)
        #expect(scheduler.complete(2) == .discardLate)
    }

    @Test func staleCallbackNeverEmitsGenerated() {
        var scheduler = FramePairScheduler()
        #expect(scheduler.begin(3) == .hold)
        #expect(scheduler.invalidate() == .releaseReal)
        #expect(scheduler.complete(3) == .discardLate)
        #expect(scheduler.complete(2) == .none)
    }

    @Test func onlyOnePairCanBeInFlight() {
        var scheduler = FramePairScheduler()
        #expect(scheduler.begin(4) == .hold)
        #expect(scheduler.begin(5) == .none)
        #expect(scheduler.expire(4) == .releaseReal)
        #expect(scheduler.begin(5) == .none)
        scheduler.abandon(4)
        #expect(scheduler.begin(5) == .hold)
    }

    @Test func resetDropsAllPairState() {
        var scheduler = FramePairScheduler()
        #expect(scheduler.begin(6) == .hold)
        scheduler.reset()
        #expect(scheduler.complete(6) == .none)
        #expect(scheduler.begin(7) == .hold)
    }
}

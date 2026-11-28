import Testing
@testable import FramePlanning

struct FramePlacementTests {
    @Test func uniqueWhileGeneratingHoldsInSlotInsteadOfKillingPair() {
        // The A-bucket double-kill: a unique frame arriving during VT must wait, not expire
        // the active pair and then be skipped itself.
        #expect(placeFrame(pairActive: true, waitingFull: false, decision: .generated(0.5),
                           modelReady: true) == .holdInSlot)
        #expect(placeFrame(pairActive: true, waitingFull: false, decision: .real,
                           modelReady: true) == .holdInSlot)
    }

@Test func duplicateDecisionPassesThroughWithoutStartingVT() {
    #expect(placeFrame(pairActive: false, waitingFull: false,
                       decision: .duplicate, modelReady: true) == .passThrough)
    #expect(placeFrame(pairActive: false, waitingFull: false,
                       decision: .duplicate, modelReady: false) == .passThrough)
}
    @Test func repeatDuringGenerationStillDropsWithoutTouchingPair() {
        #expect(placeFrame(pairActive: true, waitingFull: false, decision: .drop,
                           modelReady: true) == .drop)
    }

    @Test func idleModelStartsGenerationImmediately() {
        #expect(placeFrame(pairActive: false, waitingFull: false, decision: .generated(0.5),
                           modelReady: true) == .startGeneration)
        #expect(placeFrame(pairActive: false, waitingFull: false, decision: .real,
                           modelReady: true) == .passThrough)
        #expect(placeFrame(pairActive: false, waitingFull: false, decision: .drop,
                           modelReady: true) == .drop)
    }

    @Test func busyModelPassesUniqueThroughInsteadOfQueueing() {
        // A genuinely busy model must not accumulate frames: real frames always win.
        #expect(placeFrame(pairActive: false, waitingFull: false, decision: .generated(0.5),
                           modelReady: false) == .passThrough)
    }

    @Test func waitingFullExpiresPairAndHoldsNewest() {
        // Two source frames behind: only then is the active pair released; the stale waiting
        // frame is flushed and only the newest picture is held.
        #expect(placeFrame(pairActive: true, waitingFull: true, decision: .generated(0.5),
                           modelReady: true) == .expirePairHoldNewest)
        #expect(placeFrame(pairActive: true, waitingFull: true, decision: .real,
                           modelReady: true) == .expirePairHoldNewest)
    }
}

struct PresentationGateTests {
    @Test func firstFramePresentsImmediately() {
        let gate = PresentationGate()
        #expect(gate.canPresent(targetAt: 1.0, minFrameInterval: 1.0 / 60.0))
    }

    @Test func throttlesOnTargetClockNotCompletionTime() {
        var gate = PresentationGate()
        #expect(gate.canPresent(targetAt: 10.000, minFrameInterval: 1.0 / 60.0))
        gate.notePresented(targetAt: 10.000)
        // Render completion jitter never enters this math: only target timestamps do.
        #expect(!gate.canPresent(targetAt: 10.010, minFrameInterval: 1.0 / 60.0))
        #expect(gate.canPresent(targetAt: 10.0167, minFrameInterval: 1.0 / 60.0))
        gate.notePresented(targetAt: 10.0167)
        #expect(!gate.canPresent(targetAt: 10.020, minFrameInterval: 1.0 / 60.0))
    }

    @Test func missedFramesDoNotAccumulateBurstCredits() {
        var gate = PresentationGate()
        gate.notePresented(targetAt: 1.0)
        // A 110 ms stall must not allow a burst of catch-up presentations.
        #expect(gate.canPresent(targetAt: 1.110, minFrameInterval: 1.0 / 60.0))
        gate.notePresented(targetAt: 1.110)
        #expect(!gate.canPresent(targetAt: 1.118, minFrameInterval: 1.0 / 60.0))
        #expect(gate.canPresent(targetAt: 1.127, minFrameInterval: 1.0 / 60.0))
    }

    @Test func failedRenderLeavesBeatUncommittedSoNextTickCanRecover() {
        var gate = PresentationGate()
        #expect(gate.canPresent(targetAt: 10.0, minFrameInterval: 1.0 / 60.0))
        // Render fails → notePresented is never called; the next tick may present again.
        #expect(gate.canPresent(targetAt: 10.0083, minFrameInterval: 1.0 / 60.0))
        gate.notePresented(targetAt: 10.0083)
        #expect(!gate.canPresent(targetAt: 10.012, minFrameInterval: 1.0 / 60.0))
    }

    @Test func resetClearsHistory() {
        var gate = PresentationGate()
        gate.notePresented(targetAt: 10.0)
        gate.reset()
        #expect(gate.canPresent(targetAt: 10.001, minFrameInterval: 1.0 / 60.0))
    }
}

struct StreamDiscontinuityTests {
    @Test func recoveredReferenceWithoutLossDoesNotResetInterpolation() {
        #expect(!shouldSignalDiscontinuity(framesLost: 0, recovered: true))
        #expect(!shouldSignalDiscontinuity(framesLost: 0, recovered: false))
    }

    @Test func actualLossSignalsDiscontinuity() {
        #expect(shouldSignalDiscontinuity(framesLost: 3, recovered: false))
        #expect(shouldSignalDiscontinuity(framesLost: 3, recovered: true))
    }
}

import Testing
@testable import FramePlanning

@Test func locked30fpsEmitsOnePairPerUniqueFrame() {
    var plan = FrameGenerationPlan()
    // 30 fps game: new, repeat, new, repeat at 60 fps arrival times.
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .generated(0.5))
    #expect(plan.decide(repeatFrame: true, stillScene: false,
                        mode: .fps60, canGenerate: true) == .drop)
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .generated(0.5))
    #expect(plan.decide(repeatFrame: true, stillScene: false,
                        mode: .fps60, canGenerate: true) == .drop)
}

@Test func busyModelStillDropsDuplicatesAndAdvancesCadence() {
    var plan = FrameGenerationPlan()
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .generated(0.5))
    #expect(plan.decide(repeatFrame: true, stillScene: false,
                        mode: .fps60, canGenerate: false) == .drop)
    // Busy unique frame is real-only, but the next duplicate is still dropped and the next unique
    // still gets an in-between. This is the state that used to alternate real frames and rewind.
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: false) == .real)
    #expect(plan.decide(repeatFrame: true, stillScene: false,
                        mode: .fps60, canGenerate: true) == .drop)
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .generated(0.5))
}

@Test func stillScenePassesEveryRealFrameWithoutGeneration() {
    var plan = FrameGenerationPlan()
    for _ in 0..<4 {
        #expect(plan.decide(repeatFrame: true, stillScene: true,
                            mode: .fps60, canGenerate: true) == .real)
    }
    // Motion resumes right after the static run: the index distance is large, so the first
    // unique picture generates immediately.
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .generated(0.5))
}

@Test func longRepeatRunNeverFreezes() {
    var plan = FrameGenerationPlan()
    var reals = 0
    for _ in 0..<8 {
        let decision = plan.decide(repeatFrame: true, stillScene: false,
                                   mode: .fps60, canGenerate: true)
        if decision == .real { reals += 1 }
    }
    #expect(reals >= 2)
}

@Test func explicitModeWithUniqueFramesPassesThrough() {
    var plan = FrameGenerationPlan()
    for _ in 0..<8 {
        let decision = plan.decide(repeatFrame: false, stillScene: false,
                                   mode: .fps60, canGenerate: true)
        #expect(decision != .drop)
    }
}

@Test func offStaysNative() {
    var plan = FrameGenerationPlan()
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .off, canGenerate: true) == .real)
    #expect(plan.decide(repeatFrame: true, stillScene: false,
                        mode: .off, canGenerate: true) == .real)
}

@Test func explicitModeNeverStopsGeneration() {
    var plan = FrameGenerationPlan()
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .generated(0.5))
    #expect(!plan.lastCreditSkip)
    #expect(plan.decide(repeatFrame: true, stillScene: false,
                        mode: .fps60, canGenerate: true) == .drop)
    #expect(!plan.lastCreditSkip)
}

@Test func adjacentUniqueFramesPassThroughWithoutGeneration() {
    var plan = FrameGenerationPlan()
    // A true 60 fps source has no repeated picture between unique frames: it must not be
    // upsampled to 120 fps. The index distance between consecutive uniques is 1.
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .generated(0.5))
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .real)
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .real)
    #expect(plan.lastCreditSkip)
}

@Test func uniqueAfterRepeatGeneratesDespiteWallClockJitter() {
    var plan = FrameGenerationPlan()
    _ = plan.decide(repeatFrame: false, stillScene: false,
                    mode: .fps60, canGenerate: true)
    _ = plan.decide(repeatFrame: true, stillScene: false,
                    mode: .fps60, canGenerate: true)
    // Wi-Fi can deliver this unique frame barely 24 ms after the previous one; the old
    // wall-clock credit starved here, but the stream phase has a repeat in between, so this
    // must still generate.
    let decision = plan.decide(repeatFrame: false, stillScene: false,
                               mode: .fps60, canGenerate: true)
    #expect(decision == .generated(0.5))
    #expect(!plan.lastCreditSkip)
}

@Test func busyModelKeepsPhaseAcrossRealPassThrough() {
    var plan = FrameGenerationPlan()
    _ = plan.decide(repeatFrame: false, stillScene: false,
                    mode: .fps60, canGenerate: true)
    _ = plan.decide(repeatFrame: true, stillScene: false,
                    mode: .fps60, canGenerate: true)
    // Model busy: real pass-through, but the phase index must advance so the next unique
    // frame after the following repeat still generates.
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: false) == .real)
    #expect(!plan.lastCreditSkip)
    _ = plan.decide(repeatFrame: true, stillScene: false,
                    mode: .fps60, canGenerate: true)
    #expect(plan.decide(repeatFrame: false, stillScene: false,
                        mode: .fps60, canGenerate: true) == .generated(0.5))
}

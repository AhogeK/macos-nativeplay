import Testing
@testable import FramePlanning

@Test func explicitModeGeneratesUniqueTransportFramesAndDropsRepeats() {
    var plan = FrameGenerationPlan()
    for _ in 0..<4 {
        #expect(plan.decide(repeatFrame: false, stillScene: false,
                            mode: .fps120, canGenerate: true) == .generated(0.5))
        #expect(plan.decide(repeatFrame: true, stillScene: false,
                            mode: .fps120, canGenerate: true) == .drop)
    }
}

@Test func thirtyFpsGameInSixtyFpsTransportImprovesOnAnyDisplay() {
    var plan = FrameGenerationPlan()
    // A 30 fps game is encoded as A,A,B,B. Generating on the first copy of each picture and
    // dropping the duplicate yields an in-between plus a real frame every 33.3 ms: 60 fps output,
    // whether the display beat is 60 Hz or 120 Hz.
    let isDuplicate = [false, true, false, true, false, true]
    var generated = 0
    var real = 0
    for isRepeat in isDuplicate {
        switch plan.decide(repeatFrame: isRepeat, stillScene: false,
                           mode: .fps120, canGenerate: true) {
        case .generated: generated += 1
        case .real: real += 1
        case .drop: break
        case .duplicate: #expect(Bool(false))
        }
    }
    #expect(generated == 3)
    #expect(generated + real == 3)
}
@Test func stillSceneDuplicatesRealWithoutVTToHold120Output() {
    var plan = FrameGenerationPlan()
    for _ in 0..<8 {
        #expect(plan.decide(repeatFrame: true, stillScene: true,
                            mode: .fps120, canGenerate: true) == .duplicate)
    }
    #expect(plan.decide(repeatFrame: true, stillScene: true,
                        mode: .off, canGenerate: true) == .real)
}

@Test func stillDuplicateDoesNotDependOnVTModelReadiness() {
    var plan = FrameGenerationPlan()
    #expect(plan.decide(repeatFrame: true, stillScene: true,
                        mode: .fps120, canGenerate: true) == .duplicate)
    #expect(plan.decide(repeatFrame: true, stillScene: true,
                        mode: .fps120, canGenerate: false) == .real)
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
                        mode: .fps120, canGenerate: true) == .generated(0.5))
    #expect(!plan.lastCreditSkip)
    #expect(plan.decide(repeatFrame: true, stillScene: false,
                        mode: .fps120, canGenerate: true) == .drop)
    #expect(!plan.lastCreditSkip)
}

@Test func uniqueAfterRepeatGeneratesDespiteWallClockJitter() {
    var plan = FrameGenerationPlan()
    _ = plan.decide(repeatFrame: false, stillScene: false,
                    mode: .fps120, canGenerate: true)
    _ = plan.decide(repeatFrame: true, stillScene: false,
                    mode: .fps120, canGenerate: true)
    let decision = plan.decide(repeatFrame: false, stillScene: false,
                               mode: .fps120, canGenerate: true)
    #expect(decision == .generated(0.5))
    #expect(!plan.lastCreditSkip)
}

import Testing
@testable import FramePlanning

@Test func locked30fpsEmitsOnePairPerUniqueFrame() {
    var plan = FrameGenerationPlan()
    // 30 fps game: new, repeat, new, repeat at 60 fps arrival times.
    #expect(plan.decide(arrived: 0, repeatFrame: false, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: true) == .generated(0.5))
    #expect(plan.decide(arrived: 1.0 / 60, repeatFrame: true, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: true) == .drop)
    #expect(plan.decide(arrived: 2.0 / 60, repeatFrame: false, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: true) == .generated(0.5))
    #expect(plan.decide(arrived: 3.0 / 60, repeatFrame: true, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: true) == .drop)
}

@Test func busyModelStillDropsDuplicatesAndAdvancesCadence() {
    var plan = FrameGenerationPlan()
    #expect(plan.decide(arrived: 0, repeatFrame: false, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: true) == .generated(0.5))
    #expect(plan.decide(arrived: 1.0 / 60, repeatFrame: true, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: false) == .drop)
    // Busy unique frame is real-only, but the next duplicate is still dropped and the next unique
    // still gets an in-between. This is the state that used to alternate real frames and rewind.
    #expect(plan.decide(arrived: 2.0 / 60, repeatFrame: false, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: false) == .real)
    #expect(plan.decide(arrived: 3.0 / 60, repeatFrame: true, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: true) == .drop)
    #expect(plan.decide(arrived: 4.0 / 60, repeatFrame: false, stillScene: false,
                        halfRate: true, mode: .fps60, canGenerate: true) == .generated(0.5))
}

@Test func stillSceneAlternatesInsteadOfFreezing() {
    var plan = FrameGenerationPlan()
    #expect(plan.decide(arrived: 0, repeatFrame: true, stillScene: true,
                        halfRate: true, mode: .fps60, canGenerate: true) == .real)
    #expect(plan.decide(arrived: 1.0 / 60, repeatFrame: true, stillScene: true,
                        halfRate: true, mode: .fps60, canGenerate: true) == .drop)
    #expect(plan.decide(arrived: 2.0 / 60, repeatFrame: true, stillScene: true,
                        halfRate: true, mode: .fps60, canGenerate: true) == .real)
}

@Test func longRepeatRunNeverFreezes() {
    var plan = FrameGenerationPlan()
    var reals = 0
    for i in 0..<8 {
        let decision = plan.decide(arrived: Double(i) / 60, repeatFrame: true, stillScene: false,
                                   halfRate: true, mode: .fps60, canGenerate: true)
        if decision == .real { reals += 1 }
    }
    #expect(reals >= 2)
}

@Test func stickyHalfRateWithUniqueFramesPassesThrough() {
    var plan = FrameGenerationPlan()
    for i in 0..<8 {
        let decision = plan.decide(arrived: Double(i) / 60, repeatFrame: false, stillScene: false,
                                   halfRate: true, mode: .fps60, canGenerate: true)
        #expect(decision != .drop)
    }
}

@Test func offAndNonHalfRateStayNative() {
    var plan = FrameGenerationPlan()
    #expect(plan.decide(arrived: 0, repeatFrame: false, stillScene: false,
                        halfRate: false, mode: .fps60, canGenerate: true) == .real)
    #expect(plan.decide(arrived: 1.0 / 60, repeatFrame: true, stillScene: false,
                        halfRate: true, mode: .off, canGenerate: true) == .real)
}

@Test func sourceOutside30BandStaysNativeEvenWithStickyHalfRate() {
    var plan = FrameGenerationPlan()
    // Menus and loading screens can run at 60 fps after a 30 fps game latched halfRate.
    #expect(plan.decide(arrived: 0, repeatFrame: false, stillScene: false,
                        halfRate: true, sourceFPS: 60, mode: .fps60, canGenerate: true) == .real)
    #expect(plan.decide(arrived: 1.0 / 60, repeatFrame: true, stillScene: false,
                        halfRate: true, sourceFPS: 12, mode: .fps60, canGenerate: true) == .real)
    // A real 30 fps source still generates.
    #expect(plan.decide(arrived: 2.0 / 60, repeatFrame: false, stillScene: false,
                        halfRate: true, sourceFPS: 30, mode: .fps60, canGenerate: true) == .generated(0.5))
}

import XCTest
@testable import FramePlanning

final class FrameGenerationPlanTests: XCTestCase {
    func testActiveOnlyOnHighRefreshPanel() {
        XCTAssertFalse(FrameGenerationPlan.isActive(enabled: true, refreshHz: 60))
        XCTAssertTrue(FrameGenerationPlan.isActive(enabled: true, refreshHz: 120))
        XCTAssertFalse(FrameGenerationPlan.isActive(enabled: false, refreshHz: 120))
    }

    func testMidpointIsHalfwayBetweenSourceFrames() {
        XCTAssertEqual(FrameGenerationPlan.midpoint(previous: 100, current: 116.67),
                       108.335, accuracy: 1e-9)
    }

    func testOutputBeatAt120Hz() {
        XCTAssertEqual(FrameGenerationPlan.outputInterval(refreshHz: 120), 1.0 / 120.0, accuracy: 1e-9)
    }

    func testFrameGenerationIntervalAllowsProMotionJitter() {
        XCTAssertEqual(FrameGenerationPlan.frameGenerationInterval(refreshHz: 120),
                       0.85 / 120.0, accuracy: 1e-12)
        XCTAssertLessThan(FrameGenerationPlan.frameGenerationInterval(refreshHz: 120),
                          FrameGenerationPlan.outputInterval(refreshHz: 120))
    }

    func testNormalVSyncIntervalAllowsSixtyHertzJitter() {
        XCTAssertEqual(FrameGenerationPlan.normalVSyncInterval,
                       0.85 / 60.0, accuracy: 1e-12)
    }

    func testNormalStaticGapInterpolates() {
        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                            current: 1.016,
                                                            sad: 0.01))
    }

    func testLowSadFramesRemainEligibleBeforeStaticBypass() {
        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                            current: 1.016,
                                                            sad: 0.0005))
        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                            current: 1.016,
                                                            sad: 0.0))
    }

    func testNormalJitterWithin35msStillInterpolates() {
        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                            current: 1.0333,
                                                            sad: 0.01))
    }

    func testFortyMsGapBypassesInterpolation() {
        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                             current: 1.040,
                                                             sad: 0.01))
    }
    func testRealOnlyFramesKeepTheDisplayBeat() {
        XCTAssertEqual(FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive: true), 2)
        XCTAssertEqual(FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive: false), 1)
        XCTAssertEqual(FrameGenerationPlan.queueLimit(frameGenerationActive: true), 8)
        XCTAssertEqual(FrameGenerationPlan.queueLimit(frameGenerationActive: false), 3)
    }


    func testPacketLossBypassesInterpolation() {
        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                             current: 1.080,
                                                             sad: 0.01))
    }

    func testSceneCutBypassesInterpolation() {
        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                             current: 1.016,
                                                             sad: 0.30))
    }

    func testLocalMotionPeakUsesMotionCompensatedPhase() {
        XCTAssertTrue(FrameGenerationPlan.shouldUseMotionCompensatedPhase(
            globalSad: 0.03, localPeakSad: 0.30))
        XCTAssertEqual(
            FrameGenerationPlan.interpolationPhase(useMotionCompensatedPhase: true), 0.75,
            accuracy: 1e-6)
        XCTAssertEqual(
            FrameGenerationPlan.interpolationPhase(useMotionCompensatedPhase: false), 0.5,
            accuracy: 1e-6)
    }

    func testLocalMotionPeakRequiresBothPeakAndRatio() {
        XCTAssertFalse(FrameGenerationPlan.shouldUseMotionCompensatedPhase(
            globalSad: 0.03, localPeakSad: 0.06))
        XCTAssertFalse(FrameGenerationPlan.shouldUseMotionCompensatedPhase(
            globalSad: 0.20, localPeakSad: 0.30))
    }

    func testStaticBypassEntersAtLowerThreshold() {
        XCTAssertTrue(FrameGenerationPlan.shouldBypassStatic(
            currentlyBypassed: false, sad: 0.0010))
        XCTAssertTrue(FrameGenerationPlan.shouldBypassStatic(
            currentlyBypassed: false, sad: 0.0015))
        XCTAssertFalse(FrameGenerationPlan.shouldBypassStatic(
            currentlyBypassed: false, sad: 0.0016))
    }

    func testStaticBypassRemainsActiveInsideHysteresisBand() {
        XCTAssertTrue(FrameGenerationPlan.shouldBypassStatic(
            currentlyBypassed: true, sad: 0.0020))
        XCTAssertTrue(FrameGenerationPlan.shouldBypassStatic(
            currentlyBypassed: true, sad: 0.0021))
    }

    func testStaticBypassExitsAtUpperThreshold() {
        XCTAssertFalse(FrameGenerationPlan.shouldBypassStatic(
            currentlyBypassed: true, sad: 0.0025))
        XCTAssertFalse(FrameGenerationPlan.shouldBypassStatic(
            currentlyBypassed: false, sad: 0.0030))
    }

    func testLowLatencySuppressesEffectiveFrameGeneration() {
        XCTAssertTrue(FrameGenerationPlan.isEffectivelyActive(
            frameGeneration: true, lowLatency: false))
        XCTAssertFalse(FrameGenerationPlan.isEffectivelyActive(
            frameGeneration: true, lowLatency: true))
        XCTAssertFalse(FrameGenerationPlan.isEffectivelyActive(
            frameGeneration: false, lowLatency: false))
    }

    func testHUDHidesFrameGenerationSuppressedByLowLatency() {
        XCTAssertFalse(FrameGenerationPlan.isHUDActive(
            frameGeneration: true, lowLatency: true, refreshHz: 120, hdr: false))
        XCTAssertTrue(FrameGenerationPlan.isHUDActive(
            frameGeneration: true, lowLatency: false, refreshHz: 120, hdr: false))
    }
}

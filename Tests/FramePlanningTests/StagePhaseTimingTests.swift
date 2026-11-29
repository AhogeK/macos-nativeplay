import XCTest
@testable import FramePlanning

final class StagePhaseTimingTests: XCTestCase {
    func testDecodeToPreRenderStart() {
        let t = StagePhaseTiming(decodedAt: 100,
                                 preRenderStartedAt: 100.003,
                                 preRenderCommittedAt: 0,
                                 presentTakenAt: 0,
                                 presentCommittedAt: 0,
                                 presentedAt: 0)
        XCTAssertEqual(t.decToPre, 3.0, accuracy: 0.001)
    }

    func testReadyWaitExposesPreRenderCommitToPresentTake() {
        let t = StagePhaseTiming(decodedAt: 100,
                                 preRenderStartedAt: 100.002,
                                 preRenderCommittedAt: 100.010,
                                 presentTakenAt: 100.0267,
                                 presentCommittedAt: 0,
                                 presentedAt: 0)
        XCTAssertEqual(t.readyWait ?? -1, 16.7, accuracy: 0.01)
    }

    func testPresentCommitToPresented() {
        let t = StagePhaseTiming(decodedAt: 100,
                                 preRenderStartedAt: 100.002,
                                 preRenderCommittedAt: 100.010,
                                 presentTakenAt: 100.011,
                                 presentCommittedAt: 100.030,
                                 presentedAt: 100.054)
        XCTAssertEqual(t.presentCommitToPresented ?? -1, 24.0, accuracy: 0.001)
    }

    func testReadyWaitIsNilWithoutPresentTake() {
        let t = StagePhaseTiming(decodedAt: 100,
                                 preRenderStartedAt: 100.002,
                                 preRenderCommittedAt: 100.010,
                                 presentTakenAt: 0,
                                 presentCommittedAt: 100.030,
                                 presentedAt: 100.054)
        XCTAssertNil(t.readyWait)
    }
    func testPreRenderEncodeIsStartToCommit() {
        let t = StagePhaseTiming(decodedAt: 100,
                                 preRenderStartedAt: 100.002,
                                 preRenderCommittedAt: 100.0125,
                                 presentTakenAt: 100.02,
                                 presentCommittedAt: 100.0305,
                                 presentedAt: 100.054)
        XCTAssertEqual(t.preRenderEncode ?? -1, 10.5, accuracy: 0.001)
    }

    func testPresentEncodeIsTakeToCommit() {
        let t = StagePhaseTiming(decodedAt: 100,
                                 preRenderStartedAt: 100.002,
                                 preRenderCommittedAt: 100.0125,
                                 presentTakenAt: 100.0200,
                                 presentCommittedAt: 100.0305,
                                 presentedAt: 100.054)
        XCTAssertEqual(t.presentEncode ?? -1, 10.5, accuracy: 0.001)
    }
}

import XCTest
@testable import FramePlanning

final class LowLatencyPacerStateTests: XCTestCase {
    func testHoldActiveAfterRecentCommit() {
        var pacer = LowLatencyPacer()
        pacer.noteCommitted(100)
        XCTAssertTrue(pacer.holdActive(now: 100.005))
    }

    func testHoldInactiveBeforeFirstCommitAndAfterReset() {
        var pacer = LowLatencyPacer()
        XCTAssertFalse(pacer.holdActive(now: 100))
        pacer.noteCommitted(100)
        pacer.reset()
        XCTAssertFalse(pacer.holdActive(now: 100.005))
    }

    func testCommittedAtExposesLastCommit() {
        var pacer = LowLatencyPacer()
        pacer.noteCommitted(100.5)
        XCTAssertEqual(pacer.committedAt, 100.5, accuracy: 0.001)
    }
}

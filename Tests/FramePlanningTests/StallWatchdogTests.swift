import XCTest
@testable import FramePlanning

final class StallWatchdogTests: XCTestCase {
    func testDoesNotWakeBeforeThreshold() {
        let watchdog = StallWatchdog(threshold: 0.25)
        XCTAssertFalse(watchdog.shouldForceWake(now: 100.20, lastProgressAt: 100.00))
    }

    func testWakesWhenProgressStopsForThreshold() {
        let watchdog = StallWatchdog(threshold: 0.25)
        XCTAssertTrue(watchdog.shouldForceWake(now: 100.25, lastProgressAt: 100.00))
    }

    func testDoesNotWakeWithoutAProgressBaseline() {
        let watchdog = StallWatchdog(threshold: 0.25)
        XCTAssertFalse(watchdog.shouldForceWake(now: 100.25, lastProgressAt: 0))
    }
}

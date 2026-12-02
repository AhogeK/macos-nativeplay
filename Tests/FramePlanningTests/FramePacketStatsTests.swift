import XCTest
@testable import FramePlanning

final class FramePacketStatsTests: XCTestCase {
    func testClassifyMarksIRAPAndIDR() {
        let stats = FramePacketStats.classify(
            nalTypes: [32, 33, 34, 19], bytes: 1_234, receivedAt: 12.5)

        XCTAssertEqual(stats.bytes, 1_234)
        XCTAssertEqual(stats.receivedAt, 12.5)
        XCTAssertEqual(stats.nalTypes, [32, 33, 34, 19])
        XCTAssertTrue(stats.isIRAP)
        XCTAssertTrue(stats.isIDR)
    }

    func testClassifyNonIRAPPictureIsNeitherIRAPNorIDR() {
        let stats = FramePacketStats.classify(
            nalTypes: [32, 33, 34, 1], bytes: 80, receivedAt: 0)

        XCTAssertFalse(stats.isIRAP)
        XCTAssertFalse(stats.isIDR)
    }

    func testClassifyEmptyNALListIsNeitherIRAPNorIDR() {
        let stats = FramePacketStats.classify(nalTypes: [], bytes: 0, receivedAt: 0)

        XCTAssertFalse(stats.isIRAP)
        XCTAssertFalse(stats.isIDR)
        XCTAssertEqual(stats.nalTypes, [])
    }
}

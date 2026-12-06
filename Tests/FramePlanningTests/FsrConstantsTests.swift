import FramePlanning
import XCTest

final class FsrConstantsTests: XCTestCase {
    func testEasuConstantsFollowOfficialConFormula() {
        let c = FsrEasuConstants.make(
            inputViewportWidth: 1920, inputViewportHeight: 1080,
            inputWidth: 1920, inputHeight: 1080,
            outputWidth: 3840, outputHeight: 2160,
            inputOffsetX: 0, inputOffsetY: 0)

        XCTAssertEqual(c.con0.x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(c.con0.y, 0.5, accuracy: 1e-6)
        XCTAssertEqual(c.con0.z, -0.25, accuracy: 1e-6)
        XCTAssertEqual(c.con0.w, -0.25, accuracy: 1e-6)
        XCTAssertEqual(c.con1.x, 1 / 1920, accuracy: 1e-9)
        XCTAssertEqual(c.con1.y, 1 / 1080, accuracy: 1e-9)
        XCTAssertEqual(c.con1.z, 1 / 1920, accuracy: 1e-9)
        XCTAssertEqual(c.con1.w, -1 / 1080, accuracy: 1e-9)
        XCTAssertEqual(c.con2.x, -1 / 1920, accuracy: 1e-9)
        XCTAssertEqual(c.con2.y, 2 / 1080, accuracy: 1e-9)
        XCTAssertEqual(c.con2.z, 1 / 1920, accuracy: 1e-9)
        XCTAssertEqual(c.con2.w, 2 / 1080, accuracy: 1e-9)
        XCTAssertEqual(c.con3.x, 0, accuracy: 1e-9)
        XCTAssertEqual(c.con3.y, 4 / 1080, accuracy: 1e-9)
    }

    func testEasuInputOffsetOnlyChangesCon0ZW() {
        let base = FsrEasuConstants.make(
            inputViewportWidth: 1920, inputViewportHeight: 1080,
            inputWidth: 1920, inputHeight: 1080,
            outputWidth: 3840, outputHeight: 2160,
            inputOffsetX: 0, inputOffsetY: 0)
        let offset = FsrEasuConstants.make(
            inputViewportWidth: 1920, inputViewportHeight: 1080,
            inputWidth: 1920, inputHeight: 1080,
            outputWidth: 3840, outputHeight: 2160,
            inputOffsetX: 128, inputOffsetY: 72)

        XCTAssertEqual(offset.con0.x, base.con0.x, accuracy: 1e-9)
        XCTAssertEqual(offset.con0.y, base.con0.y, accuracy: 1e-9)
        XCTAssertEqual(offset.con0.z, base.con0.z + 128, accuracy: 1e-6)
        XCTAssertEqual(offset.con0.w, base.con0.w + 72, accuracy: 1e-6)
        XCTAssertEqual(offset.con1, base.con1)
        XCTAssertEqual(offset.con2, base.con2)
        XCTAssertEqual(offset.con3, base.con3)
    }

    func testRcasSharpnessUsesOfficialStopsTransform() {
        XCTAssertEqual(FsrRcasConstants.sharpness(fromStops: 0), 1, accuracy: 1e-6)
        XCTAssertEqual(FsrRcasConstants.sharpness(fromStops: 1), 0.5, accuracy: 1e-6)
        XCTAssertEqual(FsrRcasConstants.sharpness(fromStops: 2), 0.25, accuracy: 1e-6)
    }
}

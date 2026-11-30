import XCTest

final class SDRDarkFloorTests: XCTestCase {
    private func encodedLevel(_ code: Double) -> Double {
        let y = max(code - 16.0, 0.0) / 219.0
        return pow(y, 1.0 / 2.4) * 255.0
    }

    func testLimitedRangeDarkCodesKeepTheirLevels() {
        XCTAssertEqual(encodedLevel(16), 0.0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(encodedLevel(18), 1.0)
        XCTAssertGreaterThanOrEqual(encodedLevel(20), 3.0)
        XCTAssertGreaterThanOrEqual(encodedLevel(22), 5.0)
    }
}

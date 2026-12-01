import XCTest
@testable import FramePlanning

final class RawSampleRangeTests: XCTestCase {
    func testRangeUsesHandCheckedExtrema() {
        let range = RawSampleRange(samples: [720, 940, 512, 801])
        XCTAssertEqual(range.min, 512)
        XCTAssertEqual(range.max, 940)
    }

    func testEmptyRangeIsZero() {
        let range = RawSampleRange(samples: [])
        XCTAssertEqual(range.min, 0)
        XCTAssertEqual(range.max, 0)
    }
}

import XCTest
@testable import FramePlanning

final class DualSenseTouchInputTests: XCTestCase {
    func testInactiveSecondaryContactMapsToZero() {
        let input = DualSenseTouchInput(
            active: (true, false),
            primaryX: 1,
            primaryY: 0,
            secondaryX: 0,
            secondaryY: 0)

        XCTAssertEqual(input.x.0, 1919)
        XCTAssertEqual(input.y.0, 539)
        XCTAssertEqual(input.x.1, 0)
        XCTAssertFalse(input.active.1)
    }
}

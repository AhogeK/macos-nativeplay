import XCTest
@testable import FramePlanning

final class SettingsSurfacePolicyTests: XCTestCase {
    func testPopupMenuOriginIsBelowTheButton() {
        let originY = SettingsSurfacePolicy.popupMenuOriginY(forButtonMaxY: 20)

        XCTAssertGreaterThan(originY, 20)
        XCTAssertEqual(originY, 24, accuracy: 1e-9)
    }
}

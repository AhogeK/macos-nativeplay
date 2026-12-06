import XCTest
import FramePlanning

final class FinalUpscalerSelectionTests: XCTestCase {
    func testUpscaledHdrDrawableSelectsHdrFsrVariant() {
        XCTAssertEqual(FinalUpscalerSelection.variant(usesUpscaler: true, hdrDrawable: true), .hdrFsr)
    }

    func testUpscaledSdrDrawableSelectsSdrFsrVariant() {
        XCTAssertEqual(FinalUpscalerSelection.variant(usesUpscaler: true, hdrDrawable: false), .sdrFsr)
    }

    func testDownscaledOutputUsesLinearFallback() {
        XCTAssertNil(FinalUpscalerSelection.variant(usesUpscaler: false, hdrDrawable: true))
    }
}

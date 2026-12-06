import FramePlanning
import XCTest

final class RestorationModeLineTests: XCTestCase {
    func testModeLineKeepsSeparatorBeforeRealOutput() {
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceWidth: 1920, sourceHeight: 1080, isHDR: false,
                cleaned: false, casActive: false,
                drawableWidth: 2560, drawableHeight: 1600, mode: .fit),
            "native 1080p60 SDR · 1920x1080 -> 2560x1600 [fit]")
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceWidth: 1920, sourceHeight: 1080, isHDR: false,
                cleaned: true, casActive: false,
                drawableWidth: 2560, drawableHeight: 1600, mode: .fit),
            "native 1080p60 SDR classic · 1920x1080 -> 2560x1600 [fit]")
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceWidth: 1920, sourceHeight: 1080, isHDR: false,
                cleaned: true, casActive: true,
                drawableWidth: 2560, drawableHeight: 1600, mode: .fit),
            "native 1080p60 SDR classic+cas · 1920x1080 -> 2560x1600 [fit]")
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceWidth: 1920, sourceHeight: 1080, isHDR: true,
                cleaned: false, casActive: false,
                drawableWidth: 4112, drawableHeight: 2580, mode: .stretch),
            "native 1080p60 HDR10 · 1920x1080 -> 4112x2580 [stretch]")
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceWidth: 1920, sourceHeight: 1080, isHDR: false,
                cleaned: true, casActive: false,
                drawableWidth: 2560, drawableHeight: 1600, mode: .zoom),
            "native 1080p60 SDR classic · 1920x1080 -> 2560x1600 [zoom]")
    }
}

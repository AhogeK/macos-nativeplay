import FramePlanning
import XCTest

final class RestorationModeLineTests: XCTestCase {
    func testModeLineKeepsSeparatorBeforeResolution() {
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceHeight: 1080, isHDR: false, cleaned: false, casActive: false,
                resolution: .native, outWidth: 1920, outHeight: 1080),
            "native 1080p60 SDR · Native 1920x1080")
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceHeight: 1080, isHDR: false, cleaned: true, casActive: false,
                resolution: .native, outWidth: 1920, outHeight: 1080),
            "native 1080p60 SDR classic · Native 1920x1080")
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceHeight: 1080, isHDR: false, cleaned: true, casActive: true,
                resolution: .native, outWidth: 1920, outHeight: 1080),
            "native 1080p60 SDR classic+cas · Native 1920x1080")
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceHeight: 1080, isHDR: true, cleaned: false, casActive: false,
                resolution: .native, outWidth: 1920, outHeight: 1080),
            "native 1080p60 HDR10 · Native 1920x1080")
        XCTAssertEqual(
            RestorationModeLine.native(
                sourceHeight: 1080, isHDR: false, cleaned: true, casActive: false,
                resolution: .p1440, outWidth: 2560, outHeight: 1440),
            "native 1080p60 SDR classic · Clear 1440p 2560x1440")
    }
}

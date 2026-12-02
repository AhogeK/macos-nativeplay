import FramePlanning
import XCTest

final class OutputResolutionTests: XCTestCase {
    func testNativeResolutionUsesStreamPixels() {
        let size = OutputResolution.native.size
        XCTAssertEqual(size.width, 1920)
        XCTAssertEqual(size.height, 1080)
    }

    func test1440pResolutionUsesScaledPixels() {
        let size = OutputResolution.p1440.size
        XCTAssertEqual(size.width, 2560)
        XCTAssertEqual(size.height, 1440)
    }

    func test4KResolutionUsesScaledPixels() {
        let size = OutputResolution.p2160.size
        XCTAssertEqual(size.width, 3840)
        XCTAssertEqual(size.height, 2160)
    }

    func testResolutionLabelsMatchSettingsChoices() {
        XCTAssertEqual(OutputResolution.native.label, "Native")
        XCTAssertEqual(OutputResolution.p1440.label, "1440p")
        XCTAssertEqual(OutputResolution.p2160.label, "4K")
    }

    func testResettableKeysExcludeConnectionPreferencesAndMigrationSentinel() {
        let keys = SettingsDefaults.productKeys
        XCTAssertTrue(keys.contains("cleanup"))
        XCTAssertTrue(keys.contains("restorationMode"))
        XCTAssertTrue(keys.contains("lowLatency"))
        XCTAssertTrue(keys.contains("frameGeneration"))
        XCTAssertTrue(keys.contains("outputResolution"))
        XCTAssertTrue(keys.contains("upscaleSharpness"))
        XCTAssertTrue(keys.contains("hudEnabled"))
        XCTAssertTrue(keys.contains("hudOpacity"))
        XCTAssertTrue(keys.contains("audioVolume"))
        XCTAssertTrue(keys.contains("vibration"))
        XCTAssertFalse(keys.contains("host"))
        XCTAssertFalse(keys.contains("quitAction"))
        XCTAssertFalse(keys.contains("stage2DebandV1"))
    }
}

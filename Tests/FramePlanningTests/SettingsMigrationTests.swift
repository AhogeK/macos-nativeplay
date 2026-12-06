import FramePlanning
import XCTest

final class SettingsMigrationTests: XCTestCase {
    func testStoredViewportModeWins() {
        XCTAssertEqual(SettingsMigration.viewportMode(from: ["viewportMode": "fit"]), .fit)
        XCTAssertEqual(SettingsMigration.viewportMode(from: ["viewportMode": "zoom"]), .zoom)
        XCTAssertEqual(SettingsMigration.viewportMode(from: ["viewportMode": "stretch"]), .stretch)
    }

    func testInvalidViewportModeFallsBackToFit() {
        XCTAssertEqual(SettingsMigration.viewportMode(from: ["viewportMode": "bogus"]), .fit)
        XCTAssertEqual(SettingsMigration.viewportMode(from: ["viewportMode": 42]), .fit)
    }

    func testLegacyResolutionKeysAreIgnored() {
        let values: [String: Any] = [
            "outputResolution": "p2160",
            "upscalingMode": "crisp",
            "targetResolution": "p1440",
        ]
        XCTAssertEqual(SettingsMigration.viewportMode(from: values), .fit)
    }

    func testLegacyResolutionKeysDoNotChangeOtherSettings() {
        let values: [String: Any] = [
            "outputResolution": "p1440",
            "lowLatency": true,
            "frameGeneration": false,
            "clampedCasStrength": 0.5,
        ]
        XCTAssertEqual(SettingsMigration.viewportMode(from: values), .fit)
        XCTAssertEqual(SettingsMigration.streamMode(from: values).lowLatency, true)
        XCTAssertEqual(SettingsMigration.streamMode(from: values).frameGeneration, false)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: values), 0.5)
    }

    func testMissingViewportModeUsesFit() {
        XCTAssertEqual(SettingsMigration.viewportMode(from: [:]), .fit)
    }

    func testResettableKeysExcludeLegacyResolutionAndSharpness() {
        let keys = SettingsDefaults.productKeys
        XCTAssertTrue(keys.contains("viewportMode"))
        XCTAssertTrue(keys.contains("lowLatency"))
        XCTAssertTrue(keys.contains("frameGeneration"))
        XCTAssertTrue(keys.contains("clampedCasStrength"))
        XCTAssertFalse(keys.contains("outputResolution"))
        XCTAssertFalse(keys.contains("upscaleSharpness"))
    }
}

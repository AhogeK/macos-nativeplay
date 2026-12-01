import FramePlanning
import XCTest

final class SettingsMigrationTests: XCTestCase {
    func testStoredNewResolutionWins() {
        XCTAssertEqual(SettingsMigration.outputResolution(from: ["outputResolution": "native"]), .native)
        XCTAssertEqual(SettingsMigration.outputResolution(from: ["outputResolution": "p1440"]), .p1440)
    }

    func testInvalidStoredResolutionFallsBackTo4K() {
        XCTAssertEqual(SettingsMigration.outputResolution(from: ["outputResolution": "bogus"]), .p2160)
    }

    func testMalformedStoredResolutionDoesNotUseLegacyMode() {
        XCTAssertEqual(
            SettingsMigration.outputResolution(from: [
                "outputResolution": 42,
                "upscalingMode": "off",
            ]),
            .p2160)
    }

    func testOldOffModeMigratesToNative() {
        XCTAssertEqual(SettingsMigration.outputResolution(from: ["upscalingMode": "off"]), .native)
    }

    func testOldCrispModeMigratesTo4K() {
        XCTAssertEqual(SettingsMigration.outputResolution(from: ["upscalingMode": "crisp"]), .p2160)
    }

    func testOldClearTargetKeepsItsTarget() {
        XCTAssertEqual(
            SettingsMigration.outputResolution(from: [
                "upscalingMode": "clear",
                "targetResolution": "p1440",
            ]),
            .p1440)
    }

    func testMissingResolutionMigratesTo4K() {
        XCTAssertEqual(SettingsMigration.outputResolution(from: [:]), .p2160)
    }

    func testStoredSharpnessWins() {
        XCTAssertEqual(SettingsMigration.sharpness(from: ["upscaleSharpness": 0.2]), 0.2)
    }

    func testOldSharpnessKeyMigratesWhenNewKeyIsAbsent() {
        XCTAssertEqual(SettingsMigration.sharpness(from: ["rcasSharpness": 0.7]), 0.7)
    }

    func testMalformedStoredSharpnessDoesNotUseLegacyKey() {
        XCTAssertEqual(
            SettingsMigration.sharpness(from: [
                "upscaleSharpness": "bad",
                "rcasSharpness": 0.7,
            ]),
            0.50)
    }

    func testSharpnessIsClampedToProductRange() {
        XCTAssertEqual(SettingsMigration.sharpness(from: ["upscaleSharpness": 2.0]), 1.0)
        XCTAssertEqual(SettingsMigration.sharpness(from: ["upscaleSharpness": -1.0]), 0.0)
    }

    func testMissingSharpnessUsesProductDefault() {
        XCTAssertEqual(SettingsMigration.sharpness(from: [:]), 0.50)
    }
}

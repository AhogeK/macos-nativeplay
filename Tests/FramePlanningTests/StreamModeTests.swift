import XCTest
@testable import FramePlanning

final class StreamModeTests: XCTestCase {
    func testBothLegacyFlagsResolveToLowLatency() {
        let mode = SettingsMigration.streamMode(from: [
            "lowLatency": true,
            "frameGeneration": true,
        ])
        XCTAssertEqual(mode, .lowLatency)
    }

    func testFrameGenerationFlagResolvesToFrameGeneration() {
        let mode = SettingsMigration.streamMode(from: [
            "lowLatency": false,
            "frameGeneration": true,
        ])
        XCTAssertEqual(mode, .frameGeneration)
    }

    func testNoLegacyFlagsResolveToVSync() {
        XCTAssertEqual(SettingsMigration.streamMode(from: [:]), .vsync)
    }

    func testLowLatencyModeDoesNotEnableFrameGeneration() {
        XCTAssertTrue(StreamMode.lowLatency.lowLatency)
        XCTAssertFalse(StreamMode.lowLatency.frameGeneration)
    }

    func testFrameGenerationModeDoesNotEnableLowLatency() {
        XCTAssertTrue(StreamMode.frameGeneration.frameGeneration)
        XCTAssertFalse(StreamMode.frameGeneration.lowLatency)
    }
}

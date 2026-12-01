import XCTest
import RenderShaders

final class ChromaDebugTests: XCTestCase {
    func testNeutralChromaDebugFlagIsOffByDefaultAndEnabledOnlyExplicitly() {
        XCTAssertFalse(ChromaDebugConfig.fromEnvironment([:]).neutralChroma)
        XCTAssertTrue(ChromaDebugConfig.fromEnvironment([
            "PS5STREAM_DEBUG_NEUTRAL_CHROMA": "1",
        ]).neutralChroma)
        XCTAssertFalse(ChromaDebugConfig.fromEnvironment([
            "PS5STREAM_DEBUG_NEUTRAL_CHROMA": "0",
        ]).neutralChroma)
    }

    func testChromaShiftOverrideAcceptsFiniteValuesInsideRangeOnly() {
        XCTAssertEqual(
            ChromaDebugConfig.fromEnvironment(["PS5STREAM_DEBUG_CHROMA_SHIFT": "0.5"]).shiftOverride,
            0.5)
        XCTAssertNil(ChromaDebugConfig.fromEnvironment([
            "PS5STREAM_DEBUG_CHROMA_SHIFT": "2",
        ]).shiftOverride)
        XCTAssertNil(ChromaDebugConfig.fromEnvironment([
            "PS5STREAM_DEBUG_CHROMA_SHIFT": "nan",
        ]).shiftOverride)
    }

    func testLeftSitingUsesQuarterChromaTexelUntilOverridden() {
        let config = ChromaDebugConfig(neutralChroma: false, shiftOverride: nil)
        XCTAssertEqual(config.shift(for: "Left", leftLocation: "Left"), 0.25)
        XCTAssertEqual(config.shift(for: nil, leftLocation: "Left"), 0)

        let overridden = ChromaDebugConfig(neutralChroma: false, shiftOverride: 0)
        XCTAssertEqual(overridden.shift(for: "Left", leftLocation: "Left"), 0)
    }
}

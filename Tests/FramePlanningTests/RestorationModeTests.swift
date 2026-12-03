import XCTest
@testable import FramePlanning

final class RestorationModeTests: XCTestCase {
    func testMissingRestorationDefaultsOff() {
        XCTAssertEqual(SettingsMigration.restorationMode(from: [:]), .off)
    }

    func testCleanupTrueMigratesToClassic() {
        XCTAssertEqual(SettingsMigration.restorationMode(from: ["cleanup": true]), .classic)
    }

    func testCleanupFalseMigratesToOff() {
        XCTAssertEqual(SettingsMigration.restorationMode(from: ["cleanup": false]), .off)
    }

    func testStoredRestorationWinsOverCleanupAlias() {
        XCTAssertEqual(
            SettingsMigration.restorationMode(from: [
                "restorationMode": "classic",
                "cleanup": false,
            ]),
            .classic)
    }

    func testInvalidRestorationFallsBackWithoutUsingLegacyAlias() {
        XCTAssertEqual(
            SettingsMigration.restorationMode(from: [
                "restorationMode": "bogus",
                "cleanup": true,
            ]),
            .off)
    }

    func testLegacyClearIsNotPublic() {
        XCTAssertFalse(RestorationMode.publicCases.contains(.legacyClear))
        XCTAssertTrue(RestorationMode.publicCases.contains(.classic))
    }

    func testShaderValueMapping() {
        XCTAssertEqual(RestorationMode.off.shaderValue, 0)
        XCTAssertEqual(RestorationMode.classic.shaderValue, 1)
        XCTAssertEqual(RestorationMode.legacyClear.shaderValue, 2)
        XCTAssertEqual(RestorationMode.neural.shaderValue, 0)
    }

    func testDisplayCasesHideNeural() {
        XCTAssertEqual(RestorationMode.displayCases, [.off, .classic])
    }

    func testEffectiveModeRunsClassicForSDR() {
        XCTAssertEqual(
            RestorationMode.effective(.classic, isTenBit: false, budgetLocked: false),
            .classic)
    }

    func testEffectiveModeBypassesHDR() {
        XCTAssertEqual(
            RestorationMode.effective(.classic, isTenBit: true, budgetLocked: false),
            .off)
    }

    func testEffectiveModeBypassesBudgetLock() {
        XCTAssertEqual(
            RestorationMode.effective(.classic, isTenBit: false, budgetLocked: true),
            .off)
    }

    func testEffectiveModeStaysOff() {
        XCTAssertEqual(
            RestorationMode.effective(.off, isTenBit: false, budgetLocked: false),
            .off)
    }
}

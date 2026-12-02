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
}

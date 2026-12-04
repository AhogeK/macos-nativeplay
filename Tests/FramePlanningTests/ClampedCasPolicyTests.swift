import FramePlanning
import XCTest

final class ClampedCasPolicyTests: XCTestCase {
    func testLevelsUseExpectedStrengthsAndLabels() {
        XCTAssertEqual(ClampedCasLevel.off.strength, 0.0)
        XCTAssertEqual(ClampedCasLevel.low.strength, 0.25)
        XCTAssertEqual(ClampedCasLevel.medium.strength, 0.5)
        XCTAssertEqual(ClampedCasLevel.high.strength, 1.0)
        XCTAssertEqual(ClampedCasLevel.allCases.map(\.label), ["Off", "Low", "Medium", "High"])
    }

    func testLevelSnapsIntermediateAndInvalidStrengths() {
        XCTAssertEqual(ClampedCasLevel(strength: -1), .off)
        XCTAssertEqual(ClampedCasLevel(strength: 0.0), .off)
        XCTAssertEqual(ClampedCasLevel(strength: 0.3), .low)
        XCTAssertEqual(ClampedCasLevel(strength: 0.45), .medium)
        XCTAssertEqual(ClampedCasLevel(strength: 0.75), .high)
        XCTAssertEqual(ClampedCasLevel(strength: 2), .high)
        XCTAssertEqual(ClampedCasLevel(strength: .nan), .off)
    }

    func testCasIsActiveOnlyForEffectiveClassicNativeSdrWithNonOffLevel() {
        let active = ClampedCasState(level: .medium)

        XCTAssertTrue(ClampedCasPolicy.isActive(
            effectiveMode: .classic, resolution: .native, isTenBit: false, state: active))
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: .off, resolution: .native, isTenBit: false, state: active))
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: .classic, resolution: .p1440, isTenBit: false, state: active))
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: .classic, resolution: .native, isTenBit: true, state: active))
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: .classic, resolution: .native, isTenBit: false,
            state: ClampedCasState(level: .off)))
    }

    func testBudgetLockedEffectiveModeDisablesCas() {
        let effective = RestorationMode.effective(.classic, isTenBit: false, budgetLocked: true)
        let state = ClampedCasState(level: .medium)

        XCTAssertEqual(effective, .off)
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: effective, resolution: .native, isTenBit: false, state: state))
    }

    func testMigrationDefaultsAndSnapsStoredStrengths() {
        XCTAssertEqual(SettingsDefaults.clampedCasStrength, 0.0)
        XCTAssertEqual(SettingsDefaults.clampedCasLastStrength, 0.5)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: [:]), 0.0)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: ["clampedCasStrength": 0.3]), 0.25)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: ["clampedCasStrength": 2.0]), 1.0)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: ["clampedCasStrength": -1.0]), 0.0)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: ["clampedCasStrength": "bad"]), 0.0)
        XCTAssertEqual(SettingsMigration.clampedCasLastStrength(from: [:]), 0.5)
        XCTAssertEqual(SettingsMigration.clampedCasLastStrength(
            from: ["clampedCasLastStrength": 0.3]), 0.25)
        XCTAssertEqual(SettingsMigration.clampedCasLastStrength(
            from: ["clampedCasLastStrength": -1.0]), 0.5)
    }

    func testCToggleUsesLastNonZeroLevelAndNeverStoresOffAsLast() {
        var state = ClampedCasState()
        XCTAssertEqual(state.level, .off)
        XCTAssertEqual(state.lastNonZeroLevel, .medium)

        state.toggleLevel()
        XCTAssertEqual(state.level, .medium)
        XCTAssertEqual(state.lastNonZeroLevel, .medium)

        state.setLevel(.high)
        state.setLevel(.off)
        state.toggleLevel()
        XCTAssertEqual(state.level, .high)
        XCTAssertEqual(state.lastNonZeroLevel, .high)
    }

    func testSelectingLevelRemembersItAndResetRestoresDefaults() {
        var state = ClampedCasState()
        state.setLevel(.low)
        XCTAssertEqual(state.lastNonZeroLevel, .low)

        state.setLevel(.off)
        XCTAssertEqual(state.storedStrength, 0.0)
        XCTAssertEqual(state.effectiveStrength, 0.0)

        state.reset()
        XCTAssertEqual(state.level, .off)
        XCTAssertEqual(state.lastNonZeroLevel, .medium)
    }

    func testStateNotesDescribeTheVisibleCTarget() {
        let off = ClampedCasState()
        let active = ClampedCasState(level: .medium)
        XCTAssertEqual(off.note, "Native Classic SDR CAS Off · C enables Medium")
        XCTAssertEqual(active.note, "Native Classic SDR CAS Medium · C disables")
    }
}

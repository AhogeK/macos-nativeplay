import FramePlanning
import XCTest

final class ClampedCasPolicyTests: XCTestCase {
    func testCasIsActiveOnlyForEffectiveClassicNativeSdrWithStrength() {
        let active = ClampedCasState(storedStrength: 0.5)
        let off = ClampedCasState(storedStrength: 0.0)

        XCTAssertTrue(ClampedCasPolicy.isActive(
            effectiveMode: .classic, resolution: .native, isTenBit: false, state: active))
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: .off, resolution: .native, isTenBit: false, state: active))
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: .classic, resolution: .p1440, isTenBit: false, state: active))
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: .classic, resolution: .native, isTenBit: true, state: active))
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: .classic, resolution: .native, isTenBit: false, state: off))
    }

    func testBudgetLockedEffectiveModeDisablesCas() {
        let effective = RestorationMode.effective(.classic, isTenBit: false, budgetLocked: true)
        let state = ClampedCasState(storedStrength: 0.5)

        XCTAssertEqual(effective, .off)
        XCTAssertFalse(ClampedCasPolicy.isActive(
            effectiveMode: effective, resolution: .native, isTenBit: false, state: state))
    }

    func testMissingStrengthUsesDefaultAndStoredValueIsClamped() {
        XCTAssertEqual(SettingsDefaults.clampedCasStrength, 0.0)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: [:]), 0.0)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: ["clampedCasStrength": 0.25]), 0.25)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: ["clampedCasStrength": 2.0]), 1.0)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: ["clampedCasStrength": -1.0]), 0.0)
        XCTAssertEqual(SettingsMigration.clampedCasStrength(from: ["clampedCasStrength": "bad"]), 0.0)
    }

    func testBypassAtZeroStoredStrengthStaysZero() {
        var state = ClampedCasState(storedStrength: 0.0)
        state.toggleBypass()
        XCTAssertTrue(state.temporaryBypass)
        XCTAssertEqual(state.effectiveStrength, 0.0)
        state.toggleBypass()
        XCTAssertFalse(state.temporaryBypass)
        XCTAssertEqual(state.effectiveStrength, 0.0)
    }

    func testTemporaryBypassDoesNotMutateStoredStrength() {
        var state = ClampedCasState(storedStrength: 0.7)

        state.toggleBypass()

        XCTAssertEqual(state.storedStrength, 0.7)
        XCTAssertEqual(state.effectiveStrength, 0.0)
        XCTAssertTrue(state.temporaryBypass)
    }

    func testSliderChangeClearsTemporaryBypass() {
        var state = ClampedCasState(storedStrength: 0.7)
        state.toggleBypass()

        state.setStoredStrength(0.4)

        XCTAssertEqual(state.storedStrength, 0.4)
        XCTAssertFalse(state.temporaryBypass)
        XCTAssertEqual(state.effectiveStrength, 0.4)
    }

    func testResetRestoresDefaultAndClearsTemporaryBypass() {
        var state = ClampedCasState(storedStrength: 0.7)
        state.toggleBypass()

        state.reset()

        XCTAssertEqual(state.storedStrength, SettingsDefaults.clampedCasStrength)
        XCTAssertFalse(state.temporaryBypass)
    }

    func testBypassedNoteIncludesBypassSuffix() {
        var state = ClampedCasState(storedStrength: 0.5)

        XCTAssertEqual(state.note, "Native Classic CAS 0.50 · C toggles A/B")
        state.toggleBypass()
        XCTAssertEqual(state.note, "Native Classic CAS 0.50 · C toggles A/B · bypassed")
    }
}

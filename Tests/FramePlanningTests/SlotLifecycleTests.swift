import XCTest
@testable import FramePlanning

final class SlotLifecycleTests: XCTestCase {
    func testNewSlotStartsAvailable() {
        let slot = SlotLifecycle(now: 100)
        XCTAssertEqual(slot.phase, .available)
        XCTAssertEqual(slot.heldMs(now: 100), 0, accuracy: 0.001)
    }

    func testTransitionUpdatesPhaseAndHeldTime() {
        var slot = SlotLifecycle(now: 100)
        slot.transition(to: .borrowedByPresent, now: 100.005)
        XCTAssertEqual(slot.phase, .borrowedByPresent)
        XCTAssertEqual(slot.heldMs(now: 100.025), 20, accuracy: 0.001)
    }

    func testGiveBackResetsToAvailable() {
        var slot = SlotLifecycle(now: 100)
        slot.transition(to: .inFlightPresentGPU, now: 100.010)
        slot.transition(to: .available, now: 100.020)
        XCTAssertEqual(slot.phase, .available)
        XCTAssertEqual(slot.heldMs(now: 100.025), 5, accuracy: 0.001)
    }
}

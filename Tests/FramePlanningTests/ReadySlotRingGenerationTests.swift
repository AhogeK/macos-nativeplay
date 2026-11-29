import XCTest
@testable import FramePlanning

final class ReadySlotRingGenerationTests: XCTestCase {
    func testStaleGenerationCannotFreeANewSlot() {
        var ring = ReadySlotRing(capacity: 1)
        let old = try! XCTUnwrap(ring.borrow())
        ring.rebuild()
        XCTAssertFalse(ring.giveBack(old))
        XCTAssertEqual(ring.available, 1)
    }

    func testDuplicateGiveBackIsRejected() {
        var ring = ReadySlotRing(capacity: 1)
        let slot = try! XCTUnwrap(ring.borrow())
        XCTAssertTrue(ring.giveBack(slot))
        XCTAssertFalse(ring.giveBack(slot))
    }
}

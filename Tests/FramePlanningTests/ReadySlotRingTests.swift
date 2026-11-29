import Testing
import FramePlanning

struct ReadySlotRingTests {
    @Test func borrowsUntilCapacityThenRecycles() {
        var ring = ReadySlotRing(capacity: 3)
        #expect(ring.available == 3)
        let a = ring.borrow()
        let b = ring.borrow()
        let c = ring.borrow()
        #expect(a != nil && b != nil && c != nil)
        #expect(ring.borrow() == nil, "fourth borrow must fail")
        #expect(ring.available == 0)

        ring.giveBack(a!)
        #expect(ring.available == 1)
        #expect(ring.borrow() != nil)
    }

    @Test func rebuildInvalidatesOutstandingSlots() {
        var ring = ReadySlotRing(capacity: 2)
        let old = ring.borrow()!
        ring.rebuild()
        ring.giveBack(old)
        #expect(ring.available == 2, "stale generation must not return a slot to the new ring")
        let fresh = ring.borrow()!
        #expect(fresh.generation != old.generation)
        #expect(fresh.index >= 0 && fresh.index < 2)
    }

    @Test func doubleReturnIsIgnored() {
        var ring = ReadySlotRing(capacity: 2)
        let slot = ring.borrow()!
        ring.giveBack(slot)
        ring.giveBack(slot)
        #expect(ring.available == 2)
    }
}

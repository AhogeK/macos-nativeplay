import Foundation

/// Pure bookkeeping for a fixed-size ring of offscreen textures.
///
/// The ring only tracks slot ownership and geometry generations; Metal textures stay in the
/// renderer. `rebuild()` invalidates every outstanding slot, so a frame that finishes after a
/// window resize can be returned without corrupting the new ring.
public struct ReadySlotRing: Equatable, Sendable {
    public struct Slot: Equatable, Sendable {
        public let index: Int
        public let generation: UInt64

        public init(index: Int, generation: UInt64) {
            self.index = index
            self.generation = generation
        }
    }

    public let capacity: Int
    public private(set) var generation: UInt64 = 0
    private var free: [Int]

    public init(capacity: Int = 3) {
        self.capacity = max(1, capacity)
        self.free = Array(0..<self.capacity).reversed()
    }

    public mutating func rebuild() {
        generation &+= 1
        free = Array(0..<capacity).reversed()
    }

    public mutating func borrow() -> Slot? {
        guard let index = free.popLast() else { return nil }
        return Slot(index: index, generation: generation)
    }

    @discardableResult
    public mutating func giveBack(_ slot: Slot) -> Bool {
        guard slot.generation == generation, slot.index >= 0, slot.index < capacity else { return false }
        guard !free.contains(slot.index) else { return false }
        free.append(slot.index)
        return true
    }

    public var available: Int { free.count }
}

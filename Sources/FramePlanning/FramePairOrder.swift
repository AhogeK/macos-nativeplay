import Foundation

/// How one source sequence reaches the renderer.
///
/// An interpolated sequence owns two renderer frames: Renderer's `onOutput` enqueues both the
/// midpoint and the real frame. A real-only sequence owns its own one-frame delivery (the renderer
/// may duplicate that frame to fill the source interval). These must never both exist for one
/// sequence, otherwise the interpolated pair is overwritten and only the real frame is visible.
public enum FramePairDelivery: Equatable {
    case interpolatedPair
    case realOnly
}

/// Ordered release policy for generated display pairs.
///
/// VideoToolbox completions can arrive late or out of order. Pairs are parked under a source
/// sequence and released only when every earlier sequence has also been emitted, preventing a
/// newer picture from stealing an older picture's display beat.
public struct FramePairOrder {
    public private(set) var nextSequence: UInt64
    private var deliveries: [UInt64: FramePairDelivery]

    public init(nextSequence: UInt64 = 1) {
        self.nextSequence = nextSequence
        self.deliveries = [:]
    }

    public mutating func enqueue(_ sequence: UInt64, delivery: FramePairDelivery) {
        guard sequence >= nextSequence, deliveries[sequence] == nil else { return }
        deliveries[sequence] = delivery
    }

    public func nextReady(now: CFTimeInterval,
                          targetAt: (UInt64) -> CFTimeInterval?) -> UInt64? {
        let sequence = nextSequence
        while deliveries[sequence] != nil {
            guard let target = targetAt(sequence), target <= now else { return nil }
            return sequence
        }
        return nil
    }

    @discardableResult
    public mutating func emit(_ sequence: UInt64) -> FramePairDelivery? {
        guard sequence == nextSequence, let delivery = deliveries.removeValue(forKey: sequence) else {
            return nil
        }
        nextSequence &+= 1
        return delivery
    }

    public mutating func reset(nextSequence: UInt64 = 1) {
        self.nextSequence = nextSequence
        self.deliveries.removeAll()
    }

    public mutating func skip(_ sequence: UInt64) {
        guard sequence == nextSequence else { return }
        deliveries.removeValue(forKey: sequence)
        nextSequence &+= 1
    }
}

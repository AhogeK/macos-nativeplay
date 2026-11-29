import Foundation

/// Lifecycle of one ready-texture slot. Used only for freeze forensics: the renderer owns the
/// actual synchronization, this value records the last transition and how long it has held.
public struct SlotLifecycle: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case available
        case borrowedByPreRender
        case inFlightPreRenderGPU
        case readyForPresent
        case borrowedByPresent
        case inFlightPresentGPU
    }
    public var phase: Phase
    public var changedAt: Double

    public init(now: Double) {
        self.phase = .available
        self.changedAt = now
    }

    public mutating func transition(to phase: Phase, now: Double) {
        self.phase = phase
        self.changedAt = now
    }

    public func heldMs(now: Double) -> Double {
        max(0, (now - changedAt) * 1000)
    }
}

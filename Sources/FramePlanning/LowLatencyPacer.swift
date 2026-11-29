import Foundation

/// Guards the low-latency presenter against Wi-Fi frame pairs. A frame that arrives less than
/// 10 ms after the previous commit is held until one 120 Hz beat has passed; a normally spaced
/// 60 fps frame (15–17 ms) commits immediately.
public struct LowLatencyPacer: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        case commit
        case hold(until: CFTimeInterval)
    }

    public var burstThreshold: CFTimeInterval
    public var holdDuration: CFTimeInterval
    private var lastCommitAt: CFTimeInterval = 0

    public init(burstThreshold: CFTimeInterval = 0.010,
                holdDuration: CFTimeInterval = 1.0 / 120.0) {
        self.burstThreshold = burstThreshold
        self.holdDuration = holdDuration
    }

    public mutating func decide(now: CFTimeInterval) -> Decision {
        guard lastCommitAt > 0 else { return .commit }
        let until = lastCommitAt + holdDuration
        if now >= until { return .commit }
        guard now - lastCommitAt < burstThreshold else { return .commit }
        return .hold(until: until)
    }
    public mutating func noteCommitted(_ now: CFTimeInterval) {
        lastCommitAt = now
    }

    public mutating func reset() {
        lastCommitAt = 0
    }
    /// Last `noteCommitted` timestamp, or 0 before the first commit.
    public var committedAt: CFTimeInterval { lastCommitAt }

    /// Whether a recent frame pair is currently being held before its commit.
    public func holdActive(now: CFTimeInterval) -> Bool {
        guard lastCommitAt > 0 else { return false }
        return now < lastCommitAt + holdDuration && now - lastCommitAt < burstThreshold
    }
}

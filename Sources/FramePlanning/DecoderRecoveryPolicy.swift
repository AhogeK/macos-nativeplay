import Foundation

/// Decides when repeated decode failures justify rebuilding the VideoToolbox session.
/// The counter resets on a successful frame; rebuilds are rate-limited to avoid thrashing.
public struct DecoderRecoveryPolicy: Equatable, Sendable {
    public let failureThreshold: Int
    public let rebuildCooldown: CFTimeInterval
    public private(set) var consecutiveFailures = 0
    public private(set) var lastRebuildAt: CFTimeInterval = 0

    public init(failureThreshold: Int = 30, rebuildCooldown: CFTimeInterval = 2) {
        self.failureThreshold = max(1, failureThreshold)
        self.rebuildCooldown = max(0, rebuildCooldown)
    }

    /// Returns true when the caller should invalidate and rebuild the decoder session.
    public mutating func recordFailure(now: CFTimeInterval) -> Bool {
        consecutiveFailures += 1
        guard consecutiveFailures >= failureThreshold else { return false }
        guard now - lastRebuildAt >= rebuildCooldown else { return false }
        consecutiveFailures = 0
        lastRebuildAt = now
        return true
    }

    public mutating func recordSuccess() {
        consecutiveFailures = 0
    }
    public private(set) var awaitingKeyframe = false

    public mutating func beginAwaitingKeyframe() {
        awaitingKeyframe = true
    }

    public mutating func noteIRAP() {
        awaitingKeyframe = false
    }

    public func allowsFeed(hasIRAP: Bool) -> Bool {
        !awaitingKeyframe || hasIRAP
    }
}

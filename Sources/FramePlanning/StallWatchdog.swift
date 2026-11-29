import Foundation

/// Detects a presenter that stopped making progress and needs a wake nudge. It only observes
/// timestamps; recovery and logging stay in the renderer.
public struct StallWatchdog: Equatable, Sendable {
    public let threshold: Double

    public init(threshold: Double = 0.25) {
        self.threshold = threshold
    }

    public func shouldForceWake(now: Double, lastProgressAt: Double) -> Bool {
        guard lastProgressAt > 0 else { return false }
        return now - lastProgressAt >= threshold
    }
}

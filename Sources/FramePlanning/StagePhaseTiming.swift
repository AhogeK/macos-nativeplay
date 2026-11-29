import Foundation

/// Decoded-frame phase durations shared by Stage 0 logging and tests. Times are monotonic
/// seconds; durations are milliseconds. A zero timestamp means the phase was never reached.
public struct StagePhaseTiming: Equatable, Sendable {
    public let decodedAt: Double
    public let preRenderStartedAt: Double
    public let preRenderCommittedAt: Double
    public let presentTakenAt: Double
    public let presentCommittedAt: Double
    public let presentedAt: Double

    public init(decodedAt: Double,
                preRenderStartedAt: Double,
                preRenderCommittedAt: Double,
                presentTakenAt: Double,
                presentCommittedAt: Double,
                presentedAt: Double) {
        self.decodedAt = decodedAt
        self.preRenderStartedAt = preRenderStartedAt
        self.preRenderCommittedAt = preRenderCommittedAt
        self.presentTakenAt = presentTakenAt
        self.presentCommittedAt = presentCommittedAt
        self.presentedAt = presentedAt
    }

    /// Decode complete → pre-render start. Nonzero values expose upstream backpressure.
    public var decToPre: Double {
        max(0, (preRenderStartedAt - decodedAt) * 1000)
    }

    /// Pre-render commit → present path takes the ready frame. In VSync this is the display-link
    /// wait; in low-latency mode it includes pacer hold and drawable acquisition.
    public var readyWait: Double? {
        guard preRenderCommittedAt > 0, presentTakenAt > 0 else { return nil }
        return max(0, (presentTakenAt - preRenderCommittedAt) * 1000)
    }
    /// Pre-render start → commit; includes any wait inside borrow() or command encoding.
    public var preRenderEncode: Double? {
        guard preRenderStartedAt > 0, preRenderCommittedAt > 0 else { return nil }
        return max(0, (preRenderCommittedAt - preRenderStartedAt) * 1000)
    }

    /// Present takes the ready frame → present commit; includes nextDrawable and command encoding.
    public var presentEncode: Double? {
        guard presentTakenAt > 0, presentCommittedAt > 0 else { return nil }
        return max(0, (presentCommittedAt - presentTakenAt) * 1000)
    }

    /// Present command buffer commit → presentedTime; comparable with the old 21–24 ms baseline.
    public var presentCommitToPresented: Double? {
        guard presentCommittedAt > 0, presentedAt > 0 else { return nil }
        return max(0, (presentedAt - presentCommittedAt) * 1000)
    }
}

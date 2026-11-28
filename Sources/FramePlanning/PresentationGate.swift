/// Target-timestamp presentation gate for fixed 60→120 output pacing.
///
/// The previous gate compared the display link's `tickAt` against `lastPresentAt`, which was
/// stamped *after* `nextDrawable()` and Metal encoding returned: `nextDrawable`/encode jitter
/// then stole the next beat even though the display itself was perfectly on time. This gate only
/// ever looks at the display link's monotonic `targetTimestamp` — `canPresent` is a pure
/// predicate and `notePresented` commits the beat only after a frame really rendered, so a
/// failed drawable still recovers on the next tick while completion time can never shift pacing.
public struct PresentationGate: Equatable, Sendable {
    private var lastPresentedTargetAt: Double = 0

    public init() {}

    /// Pure predicate: may a frame at `targetAt` take this beat?
    public func canPresent(targetAt: Double, minFrameInterval: Double) -> Bool {
        guard lastPresentedTargetAt > 0 else { return true }
        // 4 ms slack keeps a perfectly on-time 120 Hz tick from being rejected by rounding.
        return targetAt - lastPresentedTargetAt >= minFrameInterval - 0.004
    }

    /// Commits a beat after the frame actually rendered.
    public mutating func notePresented(targetAt: Double) {
        lastPresentedTargetAt = targetAt
    }

    public mutating func reset() { lastPresentedTargetAt = 0 }
}

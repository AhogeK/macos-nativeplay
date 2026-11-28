/// Pure placement policy for one decoded picture in explicit 60→120 generation mode.
///
/// This is the single decision point that fixes the A-bucket collision double-kill: a unique
/// picture arriving while a VT pair is in flight is *held* in the one-slot mailbox instead of
/// expiring the pair (first skip) and then being skipped itself because `inFlightPair` was still
/// set (second skip). Real frames always win when the model is unavailable, so no state machine
/// can grow an unbounded queue.
public enum FramePlacement: Equatable, Sendable {
    /// Drop a repeated picture; the in-flight pair and waiting slot are untouched.
    case drop
    /// Emit the real frame immediately (no pair, or the model is not usable right now).
    case passThrough
    /// Start VT generation for this frame now.
    case startGeneration
    /// Park this frame in the single waiting slot; it is emitted or promoted when the pair clears.
    case holdInSlot
    /// More than a full source frame behind: release the in-flight pair, flush the stale waiting
    /// frame, and hold only the newest picture.
    case expirePairHoldNewest
}

/// - Parameters:
///   - pairActive: a VT pair is currently in flight.
///   - waitingFull: the one-slot mailbox already holds a frame (implies `pairActive` in practice).
///   - decision: the planner's decision for this frame.
///   - modelReady: VT session healthy, not failed, not cooling — independent of `pairActive`,
///     because a held frame must keep its generation intent for promotion.
public func placeFrame(pairActive: Bool, waitingFull: Bool,
                       decision: FrameGenerationPlan.Decision,
                       modelReady: Bool) -> FramePlacement {
    if decision == .drop { return .drop }
    if waitingFull && pairActive { return .expirePairHoldNewest }
    if pairActive { return .holdInSlot }
    if case .generated = decision {
        return modelReady ? .startGeneration : .passThrough
    }
    return .passThrough
}

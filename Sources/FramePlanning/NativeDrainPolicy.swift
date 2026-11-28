/// Hysteresis for the native backlog drain.
///
/// The native path consumes at most one picture per 60 Hz interval (one beat skipped on a 120 Hz
/// panel). Wi-Fi delivers the transport in pairs, so a short burst is normal and must not be
/// drained — draining it would present two pictures 8.3 ms apart and reintroduce pair judder.
/// Two sustained conditions do deserve a drain, and both reset after a drain so at least the
/// threshold number of normal presents happen before the next one:
///
/// - two presents that still leave two pictures queued (`pending` at the `queueLimit - 1` edge:
///   one more late frame would overflow and drop), or
/// - four presents that still leave one picture queued (~67 ms): not a pair burst but a stuck
///   extra frame, which is what pins latency at 25–29 ms.
public enum NativeDrainPolicy {
    public static let nearLimitThreshold = 2
    public static let persistentThreshold = 4

    public struct State: Equatable, Sendable {
        public var nearLimitStreak: Int
        public var persistentStreak: Int

        public init(nearLimitStreak: Int = 0, persistentStreak: Int = 0) {
            self.nearLimitStreak = nearLimitStreak
            self.persistentStreak = persistentStreak
        }
    }

    /// - Parameters:
    ///   - state: the streaks carried from the previous present.
    ///   - backlogAfterPop: pictures still queued after this present.
    /// - Returns: the state for the next present and whether the cooldown must be skipped now.
    public static func update(_ state: State, backlogAfterPop: Int) -> (state: State, drain: Bool) {
        var next = state
        if backlogAfterPop >= 2 {
            next.nearLimitStreak += 1
            next.persistentStreak += 1
        } else if backlogAfterPop >= 1 {
            next.nearLimitStreak = 0
            next.persistentStreak += 1
        } else {
            next.nearLimitStreak = 0
            next.persistentStreak = 0
        }
        if next.nearLimitStreak >= nearLimitThreshold || next.persistentStreak >= persistentThreshold {
            return (State(), true)
        }
        return (next, false)
    }
}

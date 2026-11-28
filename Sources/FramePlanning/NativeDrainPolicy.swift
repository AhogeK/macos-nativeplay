/// Hysteresis for the native backlog drain.
///
/// The native path consumes at most one picture per 60 Hz interval (one beat skipped on a 120 Hz
/// panel). A Wi-Fi burst can leave a permanent two-frame backlog, and because the source runs at
/// 59.94 fps the queue would never drain — latency stays pinned at queue depth × 16.7 ms. When the
/// backlog persists, one free 120 Hz beat is spent on a drain; then the streak resets so at least
/// three normal presents happen before another drain. That keeps a sustained burst from turning
/// into "present on every beat" (pair judder).
public enum NativeDrainPolicy {
    public static let threshold = 3

    /// - Parameters:
    ///   - streak: consecutive presents that left a two-frame backlog.
    ///   - backlogAfterPop: pictures still queued after this present.
    /// - Returns: the streak for the next present and whether the cooldown must be skipped now.
    public static func update(streak: Int, backlogAfterPop: Int) -> (streak: Int, drain: Bool) {
        guard backlogAfterPop >= 2 else { return (0, false) }
        let next = streak + 1
        if next >= threshold { return (0, true) }
        return (next, false)
    }
}

/// Bounded one-pair policy for frame generation.
///
/// Only one real frame may wait for a VideoToolbox result at a time. A deadline or a newer
/// source frame releases that real frame immediately; the late generated result is then
/// discarded by pair identity. This keeps real frames from ever waiting behind a stale token.
public struct FramePairScheduler: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case hold
        case releaseReal
        case emitPair
        case discardLate
    }

    private var active: UInt64?
    private var expired: Set<UInt64> = []

    public init() {}

    public mutating func reset() {
        active = nil
        expired.removeAll(keepingCapacity: true)
    }

    /// Returns `.hold` when this pair becomes the single in-flight pair.
    public mutating func begin(_ id: UInt64) -> Action {
        guard active == nil else { return .none }
        active = id
        expired.remove(id)
        return .hold
    }

    /// Releases the real frame but keeps the pair registered until its callback arrives.
    public mutating func expire(_ id: UInt64) -> Action {
        guard active == id, !expired.contains(id) else { return .none }
        expired.insert(id)
        return .releaseReal
    }

    /// Called by the VT callback. The generated frame is only valid before expiry.
    public mutating func complete(_ id: UInt64) -> Action {
        guard active == id else { return .none }
        active = nil
        if expired.remove(id) != nil { return .discardLate }
        return .emitPair
    }

    /// Called when a callback is lost or a session is rebuilt.
    public mutating func abandon(_ id: UInt64) {
        guard active == id else { return }
        active = nil
        expired.remove(id)
    }

    /// Invalidates the active pair without removing it; used for decoder discontinuities.
    public mutating func invalidate() -> Action {
        guard let id = active else { return .none }
        return expire(id)
    }

    /// True while this pair is still registered but its real frame has already been released.
    /// The mailbox uses it to know that a later frame may be emitted without reordering.
    public func isExpired(_ id: UInt64) -> Bool {
        active == id && expired.contains(id)
    }
}

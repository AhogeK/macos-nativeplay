/// Tracks the lifetime of one VideoToolbox interpolation request.
///
/// A request occupies the VT session from submission until its completion callback arrives,
/// even if its presentation deadline has already fired. Dropping a late result must never make
/// the session appear idle: a second request submitted before the first callback would violate
/// VTFrameProcessor's one-request-at-a-time contract.
public struct GenerationDeadlineGate: Equatable, Sendable {
    public enum Completion: Equatable, Sendable {
        case generated
        case none
    }

    public private(set) var activeToken: UInt64?
    public private(set) var deadlineFired = false

    public init() {}

    public mutating func begin(_ token: UInt64) -> Bool {
        guard activeToken == nil else { return false }
        activeToken = token
        deadlineFired = false
        return true
    }

    /// Marks the result as too late to present. The session stays busy until `finish`.
    public mutating func expire(_ token: UInt64) -> Bool {
        guard activeToken == token else { return false }
        let first = !deadlineFired
        deadlineFired = true
        return first
    }

    /// Called only from the VT completion callback. This is the only path that frees the session.
    public mutating func finish(_ token: UInt64) -> Completion {
        guard activeToken == token else { return .none }
        activeToken = nil
        let fired = deadlineFired
        deadlineFired = false
        return fired ? .none : .generated
    }

    /// Used by `reset`: the real frame is released now, but the callback must still free the session.
    public mutating func invalidate(_ token: UInt64) -> Bool {
        guard activeToken == token else { return false }
        deadlineFired = true
        return true
    }

    /// Emergency path for a callback that never arrives. The buffers stay retained by the caller.
    public mutating func lose(_ token: UInt64) -> Bool {
        guard activeToken == token else { return false }
        activeToken = nil
        deadlineFired = false
        return true
    }
}

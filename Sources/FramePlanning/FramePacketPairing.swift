import Foundation

/// Bounded FIFO of packet stats waiting for the decoded frame that owns them.
/// Tokens are monotonic across resets so a stale decode callback cannot match a
/// record from a later session.
public struct FramePacketPairing {
    public static let pendingLimit = 64

    private struct Entry {
        let token: UInt64
        let stats: FramePacketStats
    }

    private var entries: [Entry] = []
    private var lastToken: UInt64 = 0

    public init() {}

    /// Stores stats before decode and returns the token to pass through the callback.
    public mutating func enqueue(_ stats: FramePacketStats) -> UInt64 {
        lastToken &+= 1
        entries.append(Entry(token: lastToken, stats: stats))
        if entries.count > Self.pendingLimit {
            entries.removeFirst(entries.count - Self.pendingLimit)
        }
        return lastToken
    }

    /// Consumes exactly one pending record; a second call for the same token returns nil.
    public mutating func take(_ token: UInt64) -> FramePacketStats? {
        remove(token)
    }

    /// Drops a decode failure or a never-submitted packet without shifting later tokens.
    public mutating func discard(_ token: UInt64) {
        _ = remove(token)
    }

    /// Clears a session's pending records without reusing old token values.
    public mutating func reset() {
        entries.removeAll(keepingCapacity: true)
    }

    private mutating func remove(_ token: UInt64) -> FramePacketStats? {
        guard let index = entries.firstIndex(where: { $0.token == token }) else { return nil }
        return entries.remove(at: index).stats
    }
}

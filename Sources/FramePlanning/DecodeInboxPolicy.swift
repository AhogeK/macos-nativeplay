import Foundation

/// Rules for the compressed-frame inbox between chiaki's receive thread and the decoder.
///
/// A compressed H.265 access unit cannot be dropped in the middle of a GOP: the reference chain
/// breaks and every later frame fails until a new IDR arrives. So the inbox never silently
/// discards a unit; it drops the *newest* unit, reports the overflow, and the caller asks the
/// console for an IDR.
public enum DecodeInboxPolicy: Equatable, Sendable {
    public struct Overflow: Equatable, Sendable {
        public let dropped: Int
        public let needsKeyframe: Bool
    }

    /// - Parameters:
    ///   - queued: units waiting for the decoder.
    ///   - capacity: the inbox capacity.
    /// - Returns: how many units to drop (0 or 1) and whether an IDR must be requested.
    public static func overflow(queued: Int, capacity: Int) -> Overflow {
        guard capacity > 0, queued >= capacity else { return Overflow(dropped: 0, needsKeyframe: false) }
        // Drop the unit that just arrived: the older units still decode into a usable chain up to
        // the break, and the console resends the missing picture as an IDR.
        return Overflow(dropped: 1, needsKeyframe: true)
    }

    /// True when an Annex-B access unit carries a parameter set or an IDR slice. A keyframe is the
    /// only unit that can repair a broken reference chain, so the inbox must never discard a newly
    /// arrived one.
    public static func isKeyframe(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(4096))
        var i = 0
        while i + 3 < bytes.count {
            let start: Int
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 0, bytes[i + 3] == 1 {
                start = i + 4
            } else if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                start = i + 3
            } else {
                i += 1
                continue
            }
            guard start < bytes.count else { break }
            let type = (bytes[start] >> 1) & 0x3F
            // VPS/SPS/PPS or IDR_W_RADL/IDR_N_LP.
            if type == 32 || type == 33 || type == 34 || type == 19 || type == 20 { return true }
            i = start
        }
        return false
    }
}

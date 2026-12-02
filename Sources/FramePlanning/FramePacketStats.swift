import Foundation

/// Per-packet metadata captured before VideoToolbox consumes the access unit.
/// The decoder does not expose PTS, so `receivedAt` is a receipt timestamp, not a
/// presentation timestamp.
public struct FramePacketStats: Equatable, Sendable {
    public let bytes: Int
    public let isIRAP: Bool
    public let isIDR: Bool
    public let receivedAt: Double
    public let nalTypes: [UInt8]

    public init(bytes: Int, isIRAP: Bool, isIDR: Bool, receivedAt: Double,
                nalTypes: [UInt8]) {
        self.bytes = bytes
        self.isIRAP = isIRAP
        self.isIDR = isIDR
        self.receivedAt = receivedAt
        self.nalTypes = nalTypes
    }

    public static func classify(nalTypes: [UInt8], bytes: Int,
                                receivedAt: Double) -> FramePacketStats {
        let isIRAP = nalTypes.contains { (16...21).contains(Int($0)) }
        let isIDR = nalTypes.contains { $0 == 19 || $0 == 20 }
        return FramePacketStats(
            bytes: bytes, isIRAP: isIRAP, isIDR: isIDR,
            receivedAt: receivedAt, nalTypes: nalTypes)
    }
}

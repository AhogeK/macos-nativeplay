/// Pure state machine for explicit 30→60 frame generation.
///
/// The selected interpolation mode is authoritative: when it is on, generation eligibility is
/// decided by *stream-frame index phase*, never by wall-clock arrival time. In a 30 fps game
/// inside the PS5's mandatory 60 fps transport, unique pictures are separated by exactly one
/// repeated frame, so the index distance between consecutive unique pictures is ≥ 2. A genuine
/// 60 fps source (PS5 home, 60 fps games) produces adjacent unique pictures (distance 1) and
/// passes through untouched instead of being upsampled to 120 fps. Wi-Fi arrival jitter within
/// a phase therefore can never starve generation the way the old `generateCredit` did.
///
/// Repeated pictures in the 60 fps stream are dropped (the output pair fills their slot), and a
/// static picture passes every real frame through without VT work — identical in-betweens have
/// no value, and menus must stay 60 fps. When the model is busy the real frame is still kept
/// (held or passed through) so output cadence and interpolation endpoints stay correct.
public enum FrameGenerationMode: String, Equatable, Sendable {
    case off
    case fps60
}

public struct FrameGenerationPlan: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        case drop
        case real
        case generated(Float)
    }

    /// Monotonic index of decoded stream frames; one increment per `decide` call.
    private var frameIndex: UInt64 = 0
    /// Index of the most recent unique picture, if any.
    private var lastUniqueIndex: UInt64?
    private var consecutiveDrops = 0

    /// True when `canGenerate` was available but the stream phase (no repeated frame since the
    /// previous unique picture) kept this unique frame real. Counted as `phase_skip` telemetry;
    /// with index-based phasing it can no longer starve during jittered 30 fps playback.
    public private(set) var lastCreditSkip = false

    public init() {}

    public mutating func reset() {
        frameIndex = 0
        lastUniqueIndex = nil
        consecutiveDrops = 0
        lastCreditSkip = false
    }

    /// - Parameters:
    ///   - repeatFrame: the frame comparator's decision against the previous decoded frame.
    ///   - stillScene: a static picture still carries 60 real frames; skip VT work for it.
    ///   - mode: explicit user-selected generation mode.
    ///   - canGenerate: false when the VT model is busy, failed or cooling; the frame still
    ///     advances index/phase state so timing recovers on the next eligible picture.
    public mutating func decide(repeatFrame: Bool, stillScene: Bool,
                                mode: FrameGenerationMode,
                                canGenerate: Bool) -> Decision {
        lastCreditSkip = false
        let index = frameIndex
        frameIndex &+= 1
        guard mode == .fps60 else {
            lastUniqueIndex = nil
            consecutiveDrops = 0
            return .real
        }

        if stillScene {
            consecutiveDrops = 0
            // A 1080p60 stream still carries 60 pictures when the picture is static. Never drop
            // half of them: only skip VT work. The index keeps advancing, so the first unique
            // picture after the static run has a large distance and generates immediately.
            return .real
        }
        if repeatFrame {
            consecutiveDrops += 1
            if consecutiveDrops > 2 {
                // A scene can stop moving before the cadence detector calls it still. Emitting one
                // duplicate is better than dropping every frame and freezing the output.
                consecutiveDrops = 0
                return .real
            }
            return .drop
        }

        // Unique picture. Eligible only when at least one stream frame (the repeated picture of
        // a 30 fps game) separates it from the previous unique picture; distance 1 means the
        // source is already presenting 60 fps and must pass through.
        consecutiveDrops = 0
        if let last = lastUniqueIndex, index &- last < 2 {
            lastUniqueIndex = index
            if canGenerate { lastCreditSkip = true }
            return .real
        }
        lastUniqueIndex = index
        if canGenerate { return .generated(0.5) }
        return .real
    }
}

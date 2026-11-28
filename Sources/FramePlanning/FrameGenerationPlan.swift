/// Pure state machine for fixed 1080p60 → 120 fps generation.
///
/// The PS5 transport is always 60 fps; the app cannot know the game's internal frame rate. The
/// explicit mode always requests interpolation because the game may be 30 fps even on a 60 Hz
/// display. A first copy of a picture generates; its duplicate is dropped. A still scene duplicates
/// the real frame without VT work.
///
/// This deliberately contains no game-FPS, wall-clock, or display-refresh inference. VT availability
/// is applied by placement; the presentation gate follows the physical display.
public enum FrameGenerationMode: String, Equatable, Sendable {
    case off
    case fps120
}

public struct FrameGenerationPlan: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        case drop
        case real
        case duplicate
        case generated(Float)
    }

    /// Retained for telemetry compatibility; fixed mode never skips a frame on phase.
    public private(set) var lastCreditSkip = false

    public init() {}

    public mutating func reset() {
        lastCreditSkip = false
    }

    /// - Parameters:
    ///   - repeatFrame: duplicate picture; drop it instead of generating from stale endpoints.
    ///   - stillScene: duplicate the real frame when generation is enabled.
    ///   - mode: explicit user-selected generation mode.
    ///   - canGenerate: whether the explicit generation mode is enabled.
    public mutating func decide(repeatFrame: Bool, stillScene: Bool,
                                mode: FrameGenerationMode,
                                canGenerate: Bool) -> Decision {
        lastCreditSkip = false
        guard mode == .fps120 else { return .real }
        if stillScene { return canGenerate ? .duplicate : .real }
        if repeatFrame { return .drop }
        return canGenerate ? .generated(0.5) : .real
    }
}

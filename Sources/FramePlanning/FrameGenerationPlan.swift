/// Pure state machine for 30→60 frame generation.
///
/// The PS5 sends a 30 fps game as repeated pictures inside a 60 fps stream. One decoded frame from
/// each repeat pair must be kept; the other is discarded. The kept frame normally gets one 0.5-phase
/// in-between. When the model is busy, the frame is still kept (and the duplicate still discarded) so
/// the output cadence and interpolation endpoints stay correct.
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

    private var halfPhase = false
    private var generateCredit = 1.0
    private var lastUniqueAt = -1.0
    private var consecutiveDrops = 0

    public init() {}

    public mutating func reset() {
        halfPhase = false
        generateCredit = 1
        consecutiveDrops = 0
        lastUniqueAt = -1
    }

    /// - Parameters:
    ///   - arrived: arrival time of the decoded frame, in seconds.
    ///   - repeatFrame: the cadence detector's comparison with the previous decoded frame.
    ///   - stillScene: the detector cannot distinguish repeats in a static picture; fall back to
    ///     strict alternation so a 30 fps latch does not drop every frame.
    ///   - halfRate: whether the stream has been identified as a 30 fps game.
    ///   - sourceFPS: recent unique pictures per second. 0 disables this guard for tests.
    ///   - mode: requested generation mode.
    ///   - canGenerate: false when the VT model queue is full; the frame still advances state.
    public mutating func decide(arrived: Double, repeatFrame: Bool, stillScene: Bool,
                                halfRate: Bool, sourceFPS: Int = 0,
                                mode: FrameGenerationMode,
                                canGenerate: Bool) -> Decision {
        let in30Band = sourceFPS == 0 || (sourceFPS >= 20 && sourceFPS <= 42)
        guard mode == .fps60, halfRate, in30Band else {

            halfPhase = false
            generateCredit = 1
            consecutiveDrops = 0
            return .real
        }

        if stillScene {
            consecutiveDrops = 0
            halfPhase.toggle()
            guard halfPhase else { return .drop }
            lastUniqueAt = arrived
            // Nothing moves here. Keep 30 fps output without sending stale work to the VT queue;
            // that work used to fill the backlog and cause drops when motion resumed.
            return .real
        }
        let keep: Bool
        if repeatFrame {
            consecutiveDrops += 1
            if consecutiveDrops > 2 {
                // A scene can stop moving before the cadence detector calls it still. Emitting one
                // duplicate is better than dropping every frame and freezing the output.
                consecutiveDrops = 0
                halfPhase = true
                return .real
            }
            halfPhase = false
            keep = false
        } else {
            consecutiveDrops = 0
            halfPhase = true
            keep = true
        }
        guard keep else { return .drop }
        // One in-between per unique frame caps output at 60 even when a game drifts above 30 fps.
        if lastUniqueAt >= 0 {
            generateCredit = min(generateCredit + (arrived - lastUniqueAt) * 60 - 1, 1.5)
        }
        lastUniqueAt = arrived
        if canGenerate, generateCredit >= 0.5 {
            generateCredit -= 1
            return .generated(0.5)
        }

        return .real
    }
}

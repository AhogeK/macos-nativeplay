import Foundation

/// Pure policy for the optional 60→120 Hz frame-generation path.
///
/// The source is 60 fps: one interpolation call per 16.67 ms input frame is enough for
/// `[T(n-0.5), T(n)]`. The presenter's budget is therefore one source interval, not one
/// display beat. This type deliberately has no VideoToolbox dependency so the policy is
/// testable without an ANE.
public struct FrameGenerationPlan {
    public static let minimumRefreshHz = 100.0
    public static let maximumInputGap: CFTimeInterval = 0.035
    public static let sceneCutThreshold = 0.15
    /// SDR and HDR static frames bypass VT. SDR text is otherwise softened by interpolation;
    /// HDR additionally must not alternate between an 8-bit proxy and a native 10-bit frame.
    public static let staticEnterThreshold = 0.0015
    public static let staticExitThreshold = 0.0025
    /// Local fast motion (e.g. a turning head) can corrupt a midpoint blend even when global
    /// SAD is low. Both an absolute peak and a peak/global ratio are required to trip the phase
    /// shift. The generated frame stays unique; only its phase moves toward the current frame.
    public static let localMotionPeakThreshold = 0.25
    public static let localMotionRatioThreshold = 3.0
    public static let localMotionMinimumGlobalSad = 0.01
    public static let motionCompensatedPhase: Float = 0.75

    /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
    /// 120 Hz beat lets an 8.31–8.34 ms tick through while still rejecting a duplicate present
    /// at the same target timestamp (0 ms).
    public static let frameGenerationBeatAllowance = 0.85

    /// Default 60 fps VSync uses the same jitter allowance as frame generation. A raw
    /// 16.6667 ms floor drops a whole beat when the display link target is microseconds short.
    public static let normalVSyncInterval: CFTimeInterval = frameGenerationBeatAllowance / 60.0


    /// Frame generation remains visible for HDR. The 10-bit source is downshifted to 8-bit
    /// before VideoToolbox interpolation, so the HUD must no longer hide the cadence in HDR.
    /// Low latency presentation suppresses frame generation, so the HUD follows the effective mode.
    public static func isHUDActive(frameGeneration: Bool, lowLatency: Bool,
                                   refreshHz: Double, hdr: Bool) -> Bool {
        _ = hdr
        return isActive(
            enabled: isEffectivelyActive(frameGeneration: frameGeneration, lowLatency: lowLatency),
            refreshHz: refreshHz)
    }

    /// Low latency and frame generation are mutually exclusive modes. The preference is
    /// retained, but interpolation is only effective when low latency presentation is off.
    /// This applies only the mode conflict; the refresh-rate gate remains in `isActive`
    /// and `isHUDActive`.
    public static func isEffectivelyActive(frameGeneration: Bool, lowLatency: Bool) -> Bool {
        frameGeneration && !lowLatency
    }

    /// Stateful hysteresis for static frames in both source formats. `currentlyBypassed` is
    /// required because two consecutive SADs inside the band cannot reconstruct the earlier state.
    public static func shouldBypassStatic(currentlyBypassed: Bool, sad: Double) -> Bool {
        if currentlyBypassed { return sad < staticExitThreshold }
        return sad <= staticEnterThreshold
    }
    public static func isActive(enabled: Bool, refreshHz: Double) -> Bool {
        enabled && refreshHz >= minimumRefreshHz - 0.5
    }

    /// A real-only source frame must fill every display beat of its source interval.
    public static func realOnlyOutputCount(frameGenerationActive: Bool) -> Int {
        frameGenerationActive ? 2 : 1
    }

    /// The double-beat pipeline needs room for generated pairs without dropping them.
    public static func queueLimit(frameGenerationActive: Bool) -> Int {
        frameGenerationActive ? 8 : 3
    }

    public static func midpoint(previous: CFTimeInterval, current: CFTimeInterval) -> CFTimeInterval {
        (previous + current) * 0.5
    }

    public static func outputInterval(refreshHz: Double) -> CFTimeInterval {
        1.0 / max(refreshHz, 1)
    }

    public static func frameGenerationInterval(refreshHz: Double) -> CFTimeInterval {
        frameGenerationBeatAllowance / max(refreshHz, 1)
    }

    /// Generated pairs are deliberately delayed two source intervals so a 18–23 ms VT job can
    /// complete before its display beat. Renderer pacing and PTS use the same shifted timeline.
    public static let pairOutputDelay: CFTimeInterval = 2.0 / 60.0

    public static func pairTargetTime(sourceTime: CFTimeInterval) -> CFTimeInterval {
        sourceTime + pairOutputDelay
    }

    /// A gap longer than 50 ms means a missing source frame; a large SAD means a hard cut.
    /// Both cases must bypass interpolation rather than blending unrelated pictures.
    public static func shouldInterpolate(previous: CFTimeInterval,
                                         current: CFTimeInterval,
                                         sad: Double) -> Bool {
        guard current > previous else { return false }
        guard current - previous <= maximumInputGap else { return false }
        return sad <= sceneCutThreshold
    }

    public static func shouldUseMotionCompensatedPhase(globalSad: Double,
                                                       localPeakSad: Double) -> Bool {
        guard globalSad < sceneCutThreshold else { return false }
        guard localPeakSad > localMotionPeakThreshold else { return false }
        let denominator = max(globalSad, localMotionMinimumGlobalSad)
        return localPeakSad / denominator > localMotionRatioThreshold
    }

    /// Apple LLFI accepts phases in `(0, 1)`. A motion-shifted frame is still a real VT output;
    /// it simply weights the current source more heavily than the stale previous frame.
    public static func interpolationPhase(useMotionCompensatedPhase: Bool) -> Float {
        useMotionCompensatedPhase ? motionCompensatedPhase : 0.5
    }
}

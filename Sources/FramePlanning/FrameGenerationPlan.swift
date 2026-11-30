import Foundation

/// Pure policy for the optional 60→120 Hz frame-generation path.
///
/// The source is 60 fps: one interpolation call per 16.67 ms input frame is enough for
/// `[T(n-0.5), T(n)]`. The presenter's budget is therefore one source interval, not one
/// display beat. This type deliberately has no VideoToolbox dependency so the policy is
/// testable without an ANE.
public struct FrameGenerationPlan {
    public static let minimumRefreshHz = 100.0
    public static let maximumInputGap: CFTimeInterval = 0.050
    public static let sceneCutThreshold = 0.15

    /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
    /// 120 Hz beat lets an 8.31–8.34 ms tick through while still rejecting a duplicate present
    /// at the same target timestamp (0 ms).
    public static let frameGenerationBeatAllowance = 0.85

    public static func isActive(enabled: Bool, refreshHz: Double) -> Bool {
        enabled && refreshHz >= minimumRefreshHz - 0.5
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

    /// A gap longer than 50 ms means a missing source frame; a large SAD means a hard cut.
    /// Both cases must bypass interpolation rather than blending unrelated pictures.
    public static func shouldInterpolate(previous: CFTimeInterval,
                                         current: CFTimeInterval,
                                         sad: Double) -> Bool {
        guard current > previous else { return false }
        guard current - previous <= maximumInputGap else { return false }
        return sad <= sceneCutThreshold
    }
}

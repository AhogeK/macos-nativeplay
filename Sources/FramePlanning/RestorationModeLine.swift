import Foundation

/// Telemetry line for the source stream and the real drawable output. Kept pure so the
/// separator, arrow and mode label cannot drift.
public enum RestorationModeLine {
    public static func native(sourceWidth: Int, sourceHeight: Int, isHDR: Bool,
                              cleaned: Bool, casActive: Bool,
                              drawableWidth: Int, drawableHeight: Int,
                              mode: ScalingMode) -> String {
        let state = casActive ? " classic+cas" : cleaned ? " classic" : ""
        return "native \(sourceHeight)p60 \(isHDR ? "HDR10" : "SDR")\(state) · "
            + "\(sourceWidth)x\(sourceHeight) -> \(drawableWidth)x\(drawableHeight) [\(mode.rawValue)]"
    }
}

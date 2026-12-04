import Foundation

/// HUD/telemetry line for the 1080p source path. Kept pure so the separator cannot regress.
public enum RestorationModeLine {
    public static func native(sourceHeight: Int, isHDR: Bool, cleaned: Bool, casActive: Bool,
                              resolution: OutputResolution, outWidth: Int,
                              outHeight: Int) -> String {
        let state = casActive ? " classic+cas" : cleaned ? " classic" : ""
        let target = resolution == .native
            ? "\(resolution.label) \(resolution.size.width)x\(resolution.size.height)"
            : "Clear \(resolution.label) \(outWidth)x\(outHeight)"
        return "native \(sourceHeight)p60 \(isHDR ? "HDR10" : "SDR")\(state) · \(target)"
    }
}

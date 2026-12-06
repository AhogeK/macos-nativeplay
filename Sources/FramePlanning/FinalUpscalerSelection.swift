import Foundation

/// Final present-path upscaler selected by drawable format.
public enum FinalUpscaler: String, Sendable, Equatable {
    case sdrFsr = "fsr"
    case hdrFsr = "hdr-fsr"
}

/// Pure policy for the final present path. Downscaled output uses the linear fallback;
/// upscaled output selects the drawable-format-specific FSR variant.
public enum FinalUpscalerSelection {
    public static func variant(usesUpscaler: Bool, hdrDrawable: Bool) -> FinalUpscaler? {
        guard usesUpscaler else { return nil }
        return hdrDrawable ? .hdrFsr : .sdrFsr
    }
}

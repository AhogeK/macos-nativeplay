import simd

/// Encoded chroma samples must stay inside the local four-texel range after
/// bicubic reconstruction. The Metal clear shader mirrors this clamp for HDR.
public enum ChromaClamp {
    public static func clamp(_ value: SIMD2<Double>,
                             lo: SIMD2<Double>,
                             hi: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2<Double>(
            min(max(value.x, lo.x), hi.x),
            min(max(value.y, lo.y), hi.y)
        )
    }
}

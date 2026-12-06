import Foundation

/// Analytic transfer used by HDR FSR edge analysis. It matches the perceptual shoulder
/// already used by the frame-generation proxy, without adding a GPU LUT.
public enum HdrFsrTransfer {
    /// Input is ST.2084 PQ after limited-range decoding, already normalized to 0...1.
    public static func perceptual(fromPQ pq: Double) -> Double {
        let t = min(max(pq, 0.0), 1.0)
        return (2.1 * t) / (1.0 + 1.1 * t)
    }

    /// Inverse of `perceptual(fromPQ:)`, clamped to the normalized PQ range.
    public static func pq(fromPerceptual perceptual: Double) -> Double {
        let u = min(max(perceptual, 0.0), 1.0)
        let t = u / (2.1 - 1.1 * u)
        return min(max(t, 0.0), 1.0)
    }
}

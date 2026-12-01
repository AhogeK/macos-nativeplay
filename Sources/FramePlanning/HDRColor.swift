import Foundation

/// Pure HDR colour math for the Apple HDR10 -> EDR contract.
///
/// The Metal layer uses `extendedLinearITUR_2020` and
/// `CAEDRMetadata.hdr10(..., opticalOutputScale: 100)`. With that metadata,
/// EDR value 1.0 corresponds to 100 nits, so a PQ code is decoded to nits and
/// divided by 100. No Rec.2020 -> sRGB matrix or custom highlight roll-off is
/// applied: macOS owns system tone mapping.
public enum HDRColor {
    public static let peakNits = 10000.0
    public static let edrOutputScale = 100.0

    private static let m1 = 0.1593017578125
    private static let m2 = 78.84375
    private static let c1 = 0.8359375
    private static let c2 = 18.8515625
    private static let c3 = 18.6875

    /// ST 2084 EOTF on the legal PQ code range [0, 1]. Code 1 maps to 1.0
    /// (10000 nits).
    public static func pqEOTFNormalized(_ code: Double) -> Double {
        let c = min(max(code, 0), 1)
        let p = pow(c, 1.0 / m2)
        let num = max(p - c1, 0)
        let den = c2 - c3 * p
        return pow(num / max(den, 0.000001), 1.0 / m1)
    }

    /// Inverse ST 2084 for a luminance in nits.
    public static func pqEncodeNormalized(nits: Double) -> Double {
        let l = max(nits, 0) / peakNits
        let p = pow(l, m1)
        return pow((c1 + c2 * p) / (1 + c3 * p), m2)
    }

    /// Linear EDR value for a PQ code when `opticalOutputScale = 100`.
    /// 1 nit maps to 0.01 (well above the FP16 subnormal floor),
    /// 100 nits maps to 1.0, and 10000 nits maps to 100.0.
    public static func edrLinear(fromPQ code: Double) -> Double {
        pqEOTFNormalized(code) * edrOutputScale
    }

    /// Smooth ambient-light compensation for near-black HDR values. The input and
    /// output are nits. Pure black stays black; the lift fully fades by 20 nits.
    public static func liftShadows(nits: Double, blackLiftNits: Double) -> Double {
        guard nits > 1e-9, blackLiftNits > 0 else { return nits }
        let y = nits / edrOutputScale
        let liftScale = blackLiftNits / edrOutputScale
        let fade = 1 - smoothstep(0, 0.20, y)
        let liftedY = y + liftScale * (1 - exp(-y / 0.0015)) * fade
        return liftedY * edrOutputScale
    }

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / max(b - a, 0.000001), 0), 1)
        return t * t * (3 - 2 * t)
    }


}

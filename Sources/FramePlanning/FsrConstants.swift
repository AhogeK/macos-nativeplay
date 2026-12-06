import Foundation
import simd

/// Official AMD FSR 1 `FsrEasuConOffset` constants.
/// Source: https://raw.githubusercontent.com/GPUOpen-Effects/FidelityFX-FSR/master/ffx-fsr/ffx_fsr1.h
public struct FsrEasuConstants: Equatable, Sendable {
    public let con0: SIMD4<Float>
    public let con1: SIMD4<Float>
    public let con2: SIMD4<Float>
    public let con3: SIMD4<Float>

    public static func make(inputViewportWidth: Double, inputViewportHeight: Double,
                            inputWidth: Double, inputHeight: Double,
                            outputWidth: Double, outputHeight: Double,
                            inputOffsetX: Double, inputOffsetY: Double) -> FsrEasuConstants {
        let vw = Float(max(1, inputViewportWidth))
        let vh = Float(max(1, inputViewportHeight))
        let iw = Float(max(1, inputWidth))
        let ih = Float(max(1, inputHeight))
        let ow = Float(max(1, outputWidth))
        let oh = Float(max(1, outputHeight))
        let ox = Float(inputOffsetX)
        let oy = Float(inputOffsetY)
        let sx = vw / ow
        let sy = vh / oh
        return FsrEasuConstants(
            con0: SIMD4<Float>(sx, sy, 0.5 * sx - 0.5 + ox, 0.5 * sy - 0.5 + oy),
            con1: SIMD4<Float>(1 / iw, 1 / ih, 1 / iw, -1 / ih),
            con2: SIMD4<Float>(-1 / iw, 2 / ih, 1 / iw, 2 / ih),
            con3: SIMD4<Float>(0, 4 / ih, 0, 0))
    }
}

/// Official AMD FSR 1 `FsrRcasCon` sharpness transform.
public enum FsrRcasConstants {
    public static func sharpness(fromStops stops: Double) -> Float {
        Float(exp2(-stops))
    }
}

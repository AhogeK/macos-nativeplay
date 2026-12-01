🥷 # HDR 帧生成白字脏斑收敛报告

Date: 2026-12-01 · Status: code complete, awaiting real-device confirmation

## Objective

修复 HDR 帧生成下白字、半透明 HUD 底框仍存在的脏斑、接缝和色度杂边，同时保持 SDR 提交 `d25cda2`、帧生成调度 `e335162` 和 HDR 渲染 `161be7e` 不变。暂不提交，等待实机确认 118 到 120 FPS 下画质干净。

## Root causes and fixes

1. 硬切换接缝。旧逻辑按 `delta <= 12` 在原生 10-bit 均值和 VT 8-bit 代理还原值之间硬切，半透明底框和抗锯齿字边相邻像素会落入不同分支。现改为 `delta <= 4` 使用原生均值，`delta >= 20` 使用平滑后的 VT 结果，中间区间按 `w = delta - 4` 做 16 档整数线性插值。
2. 色度量化杂边。运动色度旧值 `code8 << 8` 把 8-bit 台阶拉成 4 个 10-bit 码值。现先把代理字节还原为 `code << 2`，内部像素只对上下左右中差值不超过 8 个 10-bit 码值的邻居取均值，再参与同一套平滑混合。
3. 合成帧被过度锐化。VT 合成帧从 8-bit 代理恢复，仍有量化噪声，却和真实帧一样使用 HDR 2.2× RCAS。现给 `FrameInterpolator.Output` 增加 `isInterpolated`，只有 VT 合成帧为 `true`，经 `QueuedFrame`/`ReadyFrame` 传到 `FitUniforms`；仅当 HDR drawable 且该帧为合成帧时，把 `sharpness` 乘以 `0.30`。真实 HDR 帧和所有 SDR 帧不变。

## Verification

- RED first: 新增 `delta = 12` 50% 混合测试和色度去量化测试，先观察到预期失败。
- `swift test`: all tests passed.
- `git diff --check`: clean, exit 0.
- Killed stale processes: `pkill -9 -x PS5Stream || true`, `pgrep -fl PS5Stream` produced no output.
- Rebuilt: `Tools/make-app.sh`, build 57, `build/PS5Stream.app`, UUID `25b9e900-1ee5-59da-a68f-5ae21e3dfeb7`.
- No commit. Next step is real-device HDR10 + frame generation check at 60 Hz VSync. If white text and translucent boxes are clean, commit this convergence. If Apple 8-bit VT remains the limiting factor, ask whether HDR frame generation should default off.

## Full source: Sources/FramePlanning/FrameGenerationSource.swift

```swift
import CoreVideo
import simd

/// Source-format policy for frame generation. VideoToolbox's low-latency interpolator accepts
/// only 8-bit `420v`, so a 10-bit HDR `x420` source is converted to limited-range 8-bit before
/// interpolation and its PQ/Rec.2020 attachments are carried across.
public enum FrameGenerationSource {
    /// `'420v'`: 8-bit bi-planar 4:2:0 video range.
    public static let eightBit420v: UInt32 = 875_704_438
    /// `'x420'`: 10-bit bi-planar 4:2:0 video range.
    public static let tenBit420v: UInt32 = 2_016_686_640

    public static func isSupported(_ pixelFormat: UInt32) -> Bool {
        pixelFormat == eightBit420v || pixelFormat == tenBit420v
    }

    public static func needsDownshift(_ pixelFormat: UInt32) -> Bool {
        pixelFormat == tenBit420v
    }

    /// P010 luma has `width` 16-bit samples per row. Chroma plane 1 is interleaved Cb/Cr:
    /// `width / 2` pixel pairs occupy `width` 16-bit samples per row.
    public static func p010SamplesPerRow(plane: Int, width: Int) -> Int {
        plane == 0 ? width : width
    }

    public static func p010Rows(plane: Int, height: Int) -> Int {
        plane == 0 ? height : height / 2
    }

    /// Rounded limited-range mapping from a 10-bit code to an 8-bit code.
    public static func eightBitCode(fromTenBitCode code: UInt16) -> UInt8 {
        UInt8(min(255, (UInt32(code) + 2) / 4))
    }

    /// P010 stores the 10-bit code in the high 10 bits: `sample = code << 6`.
    /// `(sample + 128) >> 8` is exactly `(code + 2) / 4` for codes 0...1021.
    /// Clamping the sample to `1021 << 6` saturates codes 1022 and 1023 to 255 before the
    /// 16-bit addition can wrap.
    public static func downshiftP010Samples(src: UnsafePointer<UInt16>,
                                            dst: UnsafeMutablePointer<UInt8>,
                                            count: Int) {
        let clamp = SIMD16<UInt16>(repeating: 1021 << 6)
        let bias = SIMD16<UInt16>(repeating: 128)
        let shift = SIMD16<UInt16>(repeating: 8)

        var index = 0
        while index + 16 <= count {
            let samples = UnsafeRawPointer(src.advanced(by: index))
                .loadUnaligned(as: SIMD16<UInt16>.self)
            let limited = simd_min(samples, clamp)
            let rounded = (limited &+ bias) &>> shift
            let bytes = SIMD16<UInt8>(truncatingIfNeeded: rounded)
            UnsafeMutableRawPointer(dst.advanced(by: index))
                .storeBytes(of: bytes, toByteOffset: 0, as: SIMD16<UInt8>.self)
            index += 16
        }
        while index < count {
            dst[index] = eightBitCode(fromTenBitCode: src[index] >> 6)
            index += 1
        }
    }

    /// Downshift one P010 plane with no LUT and no intermediate scratch buffer.
    /// Strides are in bytes, matching `CVPixelBufferGetBytesPerRowOfPlane`.
    public static func downshiftP010Plane(src: UnsafeRawPointer, srcStride: Int,
                                          dst: UnsafeMutableRawPointer, dstStride: Int,
                                          width: Int, height: Int) -> Bool {
        guard srcStride >= width * 2, dstStride >= width else { return false }
        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt16.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt8.self)
            downshiftP010Samples(src: srcRow, dst: dstRow, count: width)
        }
        return true
    }

    /// Maps limited-range P010 luma codes to a smooth perceptual proxy for VT interpolation.
    /// The rational shoulder `2.1t / (1 + 1.1t)` gives 168 eight-bit steps from 0 to 203 nits.
    public static func pq10BitToPerceptualProxyTable() -> [UInt8] {
        (0..<1024).map { code in
            guard code > 64 && code < 940 else { return code <= 64 ? 16 : 235 }
            let t = Double(code - 64) / 876.0
            let u = 2.1 * t / (1.0 + 1.1 * t)
            return UInt8(min(235, max(16, Int((16.0 + 219.0 * u).rounded()))))
        }
    }

    /// Exact analytic inverse of `u = 2.1t / (1 + 1.1t)`, quantized to limited-range P010.
    public static func perceptualProxyToPQ10BitTable() -> [UInt16] {
        (0..<256).map { code -> UInt16 in
            guard code > 16 && code < 235 else { return (code <= 16 ? 64 : 940) << 6 }
            let u = Double(code - 16) / 219.0
            let t = u / (2.1 - 1.1 * u)
            return UInt16(min(940, max(64, Int((64.0 + 876.0 * t).rounded())))) << 6
        }
    }

    /// P010 luma plane → 8-bit perceptual proxy luma plane.
    public static func downshiftP010LumaToPerceptualProxy(src: UnsafeRawPointer, srcStride: Int,
                                                          dst: UnsafeMutableRawPointer, dstStride: Int,
                                                          width: Int, height: Int) -> Bool {
        guard srcStride >= width * 2, dstStride >= width else { return false }
        let table = pq10BitToPerceptualProxyTable()
        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt16.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt8.self)
            for column in 0..<width {
                let code10 = Int(min(1023, srcRow[column] >> 6))
                dstRow[column] = table[code10]
            }
        }
        return true
    }

    /// 8-bit proxy luma → P010 luma using the inverse perceptual LUT only.
    public static func upshiftPerceptualProxyLumaToP010(src: UnsafeRawPointer, srcStride: Int,
                                                        dst: UnsafeMutableRawPointer, dstStride: Int,
                                                        width: Int, height: Int) -> Bool {
        guard width > 0, height > 0, srcStride >= width, dstStride >= width * 2 else { return false }
        let table = perceptualProxyToPQ10BitTable()
        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt8.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt16.self)
            var column = 0
            while column + 15 < width {
                let source = UnsafeRawPointer(srcRow.advanced(by: column)).loadUnaligned(as: SIMD16<UInt8>.self)
                var converted = SIMD16<UInt16>(repeating: 0)
                for lane in 0..<16 {
                    converted[lane] = table[Int(source[lane])]
                }
                UnsafeMutableRawPointer(dstRow.advanced(by: column)).storeBytes(of: converted, as: SIMD16<UInt16>.self)
                column += 16
            }
            while column < width {
                dstRow[column] = table[Int(srcRow[column])]
                column += 1
            }
        }
        return true
    }

    /// 8-bit proxy `420v` → 10-bit `x420`. When both native `x420` neighbours are available,
    /// static pixels are restored from their exact 10-bit mean and motion pixels use the inverse
    /// perceptual LUT with edge-preserving dequantization. Without both native frames this falls
    /// back to the inverse LUT for luma and `code8 << 8` for chroma.
    public static func upshiftPerceptualProxyToP010(src: CVPixelBuffer,
                                                    previousRaw: CVPixelBuffer?,
                                                    currentRaw: CVPixelBuffer?,
                                                    to dst: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetWidth(src) == CVPixelBufferGetWidth(dst),
              CVPixelBufferGetHeight(src) == CVPixelBufferGetHeight(dst),
              UInt32(CVPixelBufferGetPixelFormatType(src)) == eightBit420v,
              UInt32(CVPixelBufferGetPixelFormatType(dst)) == tenBit420v else { return false }
        let width = CVPixelBufferGetWidth(src)
        let height = CVPixelBufferGetHeight(src)
        let rawReady = tenBit420Available(previousRaw, width: width, height: height)
            && tenBit420Available(currentRaw, width: width, height: height)

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        guard let srcLuma = CVPixelBufferGetBaseAddressOfPlane(src, 0),
              let dstLuma = CVPixelBufferGetBaseAddressOfPlane(dst, 0),
              let srcChroma = CVPixelBufferGetBaseAddressOfPlane(src, 1),
              let dstChroma = CVPixelBufferGetBaseAddressOfPlane(dst, 1) else { return false }

        if rawReady, let previousRaw, let currentRaw {
            let lockCurrent = previousRaw !== currentRaw
            CVPixelBufferLockBaseAddress(previousRaw, .readOnly)
            if lockCurrent { CVPixelBufferLockBaseAddress(currentRaw, .readOnly) }
            defer {
                if lockCurrent { CVPixelBufferUnlockBaseAddress(currentRaw, .readOnly) }
                CVPixelBufferUnlockBaseAddress(previousRaw, .readOnly)
            }
            guard let previousLuma = CVPixelBufferGetBaseAddressOfPlane(previousRaw, 0),
                  let currentLuma = CVPixelBufferGetBaseAddressOfPlane(currentRaw, 0),
                  let previousChroma = CVPixelBufferGetBaseAddressOfPlane(previousRaw, 1),
                  let currentChroma = CVPixelBufferGetBaseAddressOfPlane(currentRaw, 1) else { return false }
            let lumaOK = upshiftPerceptualProxyLumaWithRawToP010(
                src: srcLuma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 0),
                previousRaw: previousLuma,
                previousRawStride: CVPixelBufferGetBytesPerRowOfPlane(previousRaw, 0),
                currentRaw: currentLuma,
                currentRawStride: CVPixelBufferGetBytesPerRowOfPlane(currentRaw, 0),
                dst: dstLuma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 0),
                width: width, height: height)
            let chromaOK = upshiftPerceptualProxyChromaToP010(
                src: srcChroma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 1),
                previousRaw: previousChroma,
                previousRawStride: CVPixelBufferGetBytesPerRowOfPlane(previousRaw, 1),
                currentRaw: currentChroma,
                currentRawStride: CVPixelBufferGetBytesPerRowOfPlane(currentRaw, 1),
                dst: dstChroma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 1),
                width: width, height: height / 2)
            return lumaOK && chromaOK
        }

        let lumaOK = upshiftPerceptualProxyLumaToP010(
            src: srcLuma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 0),
            dst: dstLuma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 0),
            width: width, height: height)
        let chromaOK = upshiftEightBitChromaToP010(
            src: srcChroma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 1),
            dst: dstChroma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 1),
            width: width, height: height / 2)
        return lumaOK && chromaOK
    }

    private static func tenBit420Available(_ buffer: CVPixelBuffer?, width: Int, height: Int) -> Bool {
        guard let buffer,
              UInt32(CVPixelBufferGetPixelFormatType(buffer)) == tenBit420v,
              CVPixelBufferGetWidth(buffer) == width,
              CVPixelBufferGetHeight(buffer) == height else { return false }
        return CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) >= width * 2
            && CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) >= width
    }

    private static func nativeMeanCode(_ previous: UInt16, _ current: UInt16) -> Int {
        (Int(previous >> 6) + Int(current >> 6) + 1) / 2
    }

    private static func codeDelta(_ previous: UInt16, _ current: UInt16) -> Int {
        let previousCode = previous >> 6
        let currentCode = current >> 6
        return previousCode > currentCode ? Int(previousCode - currentCode) : Int(currentCode - previousCode)
    }

    private static func blendedCode(nativeMean: Int, vtCode: Int, delta: Int) -> Int {
        if delta <= 4 { return nativeMean }
        if delta >= 20 { return vtCode }
        let weight = delta - 4
        return (nativeMean * (16 - weight) + vtCode * weight + 8) >> 4
    }


    private static func blendedSample(previous: UInt16, current: UInt16,
                                      vtSample: UInt16) -> UInt16 {
        let value = blendedCode(nativeMean: nativeMeanCode(previous, current),
                                vtCode: Int(vtSample >> 6),
                                delta: codeDelta(previous, current))
        return UInt16(value << 6)
    }


    private static func upshiftPerceptualProxyLumaWithRawToP010(
        src: UnsafeRawPointer, srcStride: Int,
        previousRaw: UnsafeRawPointer, previousRawStride: Int,
        currentRaw: UnsafeRawPointer, currentRawStride: Int,
        dst: UnsafeMutableRawPointer, dstStride: Int,
        width: Int, height: Int) -> Bool {
        guard width > 0, height > 0,
              srcStride >= width, dstStride >= width * 2,
              previousRawStride >= width * 2, currentRawStride >= width * 2,
              previousRawStride % 2 == 0, currentRawStride % 2 == 0 else { return false }
        let table = perceptualProxyToPQ10BitTable()
        let proxy = src.assumingMemoryBound(to: UInt8.self)
        let previous = previousRaw.assumingMemoryBound(to: UInt16.self)
        let current = currentRaw.assumingMemoryBound(to: UInt16.self)
        let output = dst.assumingMemoryBound(to: UInt16.self)
        let previousStride = previousRawStride / 2
        let currentStride = currentRawStride / 2

        func smoothedSample(_ x: Int, _ y: Int, _ centerSample: UInt16) -> UInt16 {
            let centerCode = Int(centerSample >> 6)
            var sum = centerCode
            var count = 1
            func include(_ code: Int) {
                if abs(code - centerCode) <= 10 {
                    sum += code
                    count += 1
                }
            }
            func includeProxy(_ px: Int, _ py: Int) {
                let value = proxy[py * srcStride + px]
                include(Int(table[Int(value)] >> 6))
            }
            if x > 0 { includeProxy(x - 1, y) }
            if x + 1 < width { includeProxy(x + 1, y) }
            if y > 0 { includeProxy(x, y - 1) }
            if y + 1 < height { includeProxy(x, y + 1) }
            return UInt16(((sum + count / 2) / count) << 6)
        }

        func resolvedSample(_ x: Int, _ y: Int, previous: UInt16,
                            current: UInt16, vtSample: UInt16) -> UInt16 {
            guard codeDelta(previous, current) > 4 else {
                return UInt16(nativeMeanCode(previous, current) << 6)
            }
            let canSmooth = x > 0 && x + 1 < width && y > 0 && y + 1 < height
            let vtResult = canSmooth ? smoothedSample(x, y, vtSample) : vtSample
            return blendedSample(previous: previous, current: current, vtSample: vtResult)
        }

        for y in 0..<height {
            let proxyRow = proxy.advanced(by: y * srcStride)
            let previousRow = previous.advanced(by: y * previousStride)
            let currentRow = current.advanced(by: y * currentStride)
            let outputRow = output.advanced(by: y * (dstStride / 2))
            var x = 0
            while x + 16 <= width {
                let bytes = UnsafeRawPointer(proxyRow.advanced(by: x))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                var converted = SIMD16<UInt16>(repeating: 0)
                for lane in 0..<16 {
                    let sampleX = x + lane
                    converted[lane] = resolvedSample(
                        sampleX, y,
                        previous: previousRow[sampleX],
                        current: currentRow[sampleX],
                        vtSample: table[Int(bytes[lane])])
                }
                UnsafeMutableRawPointer(outputRow.advanced(by: x))
                    .storeBytes(of: converted, as: SIMD16<UInt16>.self)
                x += 16
            }
            while x < width {
                outputRow[x] = resolvedSample(
                    x, y,
                    previous: previousRow[x],
                    current: currentRow[x],
                    vtSample: table[Int(proxyRow[x])])
                x += 1
            }
        }
        return true
    }

    private static func upshiftPerceptualProxyChromaToP010(
        src: UnsafeRawPointer, srcStride: Int,
        previousRaw: UnsafeRawPointer, previousRawStride: Int,
        currentRaw: UnsafeRawPointer, currentRawStride: Int,
        dst: UnsafeMutableRawPointer, dstStride: Int,
        width: Int, height: Int) -> Bool {
        guard width > 0, height > 0,
              srcStride >= width, dstStride >= width * 2,
              previousRawStride >= width * 2, currentRawStride >= width * 2,
              previousRawStride % 2 == 0, currentRawStride % 2 == 0 else { return false }
        let proxy = src.assumingMemoryBound(to: UInt8.self)
        let previous = previousRaw.assumingMemoryBound(to: UInt16.self)
        let current = currentRaw.assumingMemoryBound(to: UInt16.self)
        let output = dst.assumingMemoryBound(to: UInt16.self)
        let previousStride = previousRawStride / 2
        let currentStride = currentRawStride / 2

        func smoothedChromaCode(_ x: Int, _ y: Int, _ centerCode: Int) -> Int {
            var sum = centerCode
            var count = 1
            func include(_ px: Int, _ py: Int) {
                let code = Int(proxy[py * srcStride + px]) << 2
                if abs(code - centerCode) <= 8 {
                    sum += code
                    count += 1
                }
            }
            if x > 0 { include(x - 1, y) }
            if x + 1 < width { include(x + 1, y) }
            if y > 0 { include(x, y - 1) }
            if y + 1 < height { include(x, y + 1) }
            return (sum + count / 2) / count
        }

        func resolvedCode(_ x: Int, _ y: Int, previous: UInt16,
                          current: UInt16, vtByte: UInt8) -> Int {
            let delta = codeDelta(previous, current)
            let nativeMean = nativeMeanCode(previous, current)
            guard delta > 4 else { return nativeMean }
            let vtCode = Int(vtByte) << 2
            let canSmooth = x > 0 && x + 1 < width && y > 0 && y + 1 < height
            let vtResult = canSmooth ? smoothedChromaCode(x, y, vtCode) : vtCode
            return blendedCode(nativeMean: nativeMean, vtCode: vtResult, delta: delta)
        }

        for y in 0..<height {
            let proxyRow = proxy.advanced(by: y * srcStride)
            let previousRow = previous.advanced(by: y * previousStride)
            let currentRow = current.advanced(by: y * currentStride)
            let outputRow = output.advanced(by: y * (dstStride / 2))
            var x = 0
            while x + 16 <= width {
                let bytes = UnsafeRawPointer(proxyRow.advanced(by: x))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                var converted = SIMD16<UInt16>(repeating: 0)
                for lane in 0..<16 {
                    let sampleX = x + lane
                    let code = resolvedCode(
                        sampleX, y,
                        previous: previousRow[sampleX],
                        current: currentRow[sampleX],
                        vtByte: bytes[lane])
                    converted[lane] = UInt16(code << 6)
                }
                UnsafeMutableRawPointer(outputRow.advanced(by: x))
                    .storeBytes(of: converted, as: SIMD16<UInt16>.self)
                x += 16
            }
            while x < width {
                let code = resolvedCode(
                    x, y,
                    previous: previousRow[x],
                    current: currentRow[x],
                    vtByte: proxyRow[x])
                outputRow[x] = UInt16(code << 6)
                x += 1
            }
        }
        return true
    }

    /// 8-bit interleaved chroma → P010 chroma. `code8 << 8` restores legal 10-bit mid-grey
    /// 128 to `128 << 8 = 32768 = (512 << 6)`; the higher two bits are intentionally zero.
    public static func upshiftEightBitChromaToP010(src: UnsafeRawPointer, srcStride: Int,
                                                   dst: UnsafeMutableRawPointer, dstStride: Int,
                                                   width: Int, height: Int) -> Bool {
        guard srcStride >= width, dstStride >= width * 2 else { return false }
        let shift = SIMD16<UInt16>(repeating: 8)
        for row in 0..<height {
            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt8.self)
            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt16.self)
            var column = 0
            while column + 16 <= width {
                let bytes = UnsafeRawPointer(srcRow.advanced(by: column))
                    .loadUnaligned(as: SIMD16<UInt8>.self)
                let samples = SIMD16<UInt16>(truncatingIfNeeded: bytes) &<< shift
                UnsafeMutableRawPointer(dstRow.advanced(by: column))
                    .storeBytes(of: samples, toByteOffset: 0, as: SIMD16<UInt16>.self)
                column += 16
            }
            while column < width {
                dstRow[column] = UInt16(srcRow[column]) << 8
                column += 1
            }
        }
        return true
    }
}
```

## Full tests: Tests/FramePlanningTests/FrameGenerationSourceTests.swift

```swift
import XCTest
import CoreVideo
@testable import FramePlanning

final class FrameGenerationSourceTests: XCTestCase {
    func testRendererSourceFormatsAreSupported() {
        XCTAssertTrue(FrameGenerationSource.isSupported(FrameGenerationSource.eightBit420v))
        XCTAssertTrue(FrameGenerationSource.isSupported(FrameGenerationSource.tenBit420v))
        XCTAssertFalse(FrameGenerationSource.isSupported(0))
    }

    func testTenBitHDRSourceNeedsEightBitDownshift() {
        XCTAssertFalse(FrameGenerationSource.needsDownshift(FrameGenerationSource.eightBit420v))
        XCTAssertTrue(FrameGenerationSource.needsDownshift(FrameGenerationSource.tenBit420v))
    }

    func testTenBitLimitedRangeMapsToEightBitLimitedRange() {
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 64), 16)
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 512), 128)
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 940), 235)
    }

    func testTenBitDownshiftRoundsInsteadOfTruncating() {
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 66), 17)
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 67), 17)
        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 69), 17)
    }

    func testSIMDConversionMatchesRoundedCodeForAllTenBitCodes() {
        var src = [UInt16](repeating: 0, count: 1024)
        var dst = [UInt8](repeating: 0, count: 1024)
        for code in 0..<1024 { src[code] = UInt16(code) << 6 }
        src.withUnsafeBufferPointer { srcBuffer in
            dst.withUnsafeMutableBufferPointer { dstBuffer in
                FrameGenerationSource.downshiftP010Samples(
                    src: srcBuffer.baseAddress!, dst: dstBuffer.baseAddress!, count: 1024)
            }
        }
        for code in 0..<1024 {
            XCTAssertEqual(dst[code], FrameGenerationSource.eightBitCode(fromTenBitCode: UInt16(code)))
        }
    }

    func testSIMDPlaneDownshiftRounds() {
        let src: [UInt16] = [65 << 6, 66 << 6, 940 << 6]
        var dst = [UInt8](repeating: 0, count: 3)
        let ok = src.withUnsafeBytes { srcBytes in
            dst.withUnsafeMutableBytes { dstBytes in
                FrameGenerationSource.downshiftP010Plane(
                    src: srcBytes.baseAddress!, srcStride: 6,
                    dst: dstBytes.baseAddress!, dstStride: 3,
                    width: 3, height: 1)
            }
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(dst, [16, 17, 235])
    }

    func testInterleavedChromaPlaneUsesFullInterleavedRowWidth() {
        let frameWidth = 6
        let frameHeight = 4
        XCTAssertEqual(FrameGenerationSource.p010SamplesPerRow(plane: 1, width: frameWidth), 6)
        XCTAssertEqual(FrameGenerationSource.p010Rows(plane: 1, height: frameHeight), 2)
    }

    func testInterleavedChromaPlaneConvertsEveryCbCrSample() {
        let frameWidth = 6
        let frameHeight = 4
        let samplesPerRow = FrameGenerationSource.p010SamplesPerRow(plane: 1, width: frameWidth)
        let rows = FrameGenerationSource.p010Rows(plane: 1, height: frameHeight)
        let src: [UInt16] = [
            64 << 6, 512 << 6, 940 << 6, 66 << 6, 512 << 6, 940 << 6,
            512 << 6, 64 << 6, 512 << 6, 940 << 6, 66 << 6, 512 << 6,
        ]
        var dst = [UInt8](repeating: 0, count: samplesPerRow * rows)
        let ok = src.withUnsafeBytes { srcBytes in
            dst.withUnsafeMutableBytes { dstBytes in
                FrameGenerationSource.downshiftP010Plane(
                    src: srcBytes.baseAddress!, srcStride: samplesPerRow * 2,
                    dst: dstBytes.baseAddress!, dstStride: samplesPerRow,
                    width: samplesPerRow, height: rows)
            }
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(dst, [16, 128, 235, 17, 128, 235,
                             128, 16, 128, 235, 17, 128])
    }

    func testSIMDPlaneDownshiftRespectsStrides() {
        let srcStride = 8
        let dstStride = 5
        var src = [UInt16](repeating: 0, count: srcStride * 3)
        src[0] = 64 << 6
        src[4 + 1] = 940 << 6
        src[8 + 2] = 512 << 6
        var dst = [UInt8](repeating: 0xff, count: dstStride * 3)

        src.withUnsafeBytes { srcBytes in
            dst.withUnsafeMutableBytes { dstBytes in
                XCTAssertTrue(FrameGenerationSource.downshiftP010Plane(
                    src: srcBytes.baseAddress!, srcStride: srcStride,
                    dst: dstBytes.baseAddress!, dstStride: dstStride,
                    width: 3, height: 3))
            }
        }

        XCTAssertEqual(Array(dst[0..<3]), [16, 0, 0])
        XCTAssertEqual(Array(dst[5..<8]), [0, 235, 0])
        XCTAssertEqual(Array(dst[10..<13]), [0, 0, 128])
    }

    func testHUDDoesNotHideFrameGenerationInHDR() {
        XCTAssertTrue(FrameGenerationPlan.isHUDActive(enabled: true, refreshHz: 120, hdr: true))
        XCTAssertFalse(FrameGenerationPlan.isHUDActive(enabled: true, refreshHz: 60, hdr: true))
    }

    func testPerceptualProxyForwardTableIsMonotonicAndClamped() {
        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        XCTAssertEqual(table.count, 1024)
        XCTAssertEqual(table[0], 16)
        XCTAssertEqual(table[64], 16)
        XCTAssertEqual(table[940], 235)
        XCTAssertEqual(table[1023], 235)
        for code in 1..<1024 {
            XCTAssertGreaterThanOrEqual(table[code], table[code - 1])
        }
    }

    func testPerceptualProxyExpandsZeroTo203Nits() {
        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let paperWhiteCode = Int((HDRColor.pqEncodeNormalized(nits: 203.0) * 1023.0).rounded())
        let levels = Set(table[0...paperWhiteCode])
        XCTAssertGreaterThanOrEqual(levels.count, 165)
    }

    func testPerceptualProxyRoundTripErrorIsLimitedByEightBitBinning() {
        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        var worst = 0
        var darkCounts = [Int: Int]()
        for code in 64...940 {
            let proxy = Int(forward[code])
            if code <= 200 { darkCounts[proxy, default: 0] += 1 }
            worst = max(worst, abs(Int(inverse[proxy] >> 6) - code))
        }
        XCTAssertLessThanOrEqual(darkCounts.values.max() ?? 0, 3)
        XCTAssertLessThanOrEqual(worst, 4)

        let paperWhiteCode = 594
        let restored = Int(inverse[Int(forward[paperWhiteCode])] >> 6)
        XCTAssertEqual(restored, paperWhiteCode)
    }

    func testEightBitChromaUpshiftZeroExtendsAndShiftsEightBits() {
        let source: [UInt8] = [16, 128, 235]
        var destination = [UInt16](repeating: 0, count: source.count)
        source.withUnsafeBytes { src in
            destination.withUnsafeMutableBytes { dst in
                XCTAssertTrue(FrameGenerationSource.upshiftEightBitChromaToP010(
                    src: src.baseAddress!, srcStride: source.count,
                    dst: dst.baseAddress!, dstStride: source.count * 2,
                    width: source.count, height: 1))
            }
        }
        XCTAssertEqual(destination, [16 << 8, 128 << 8, 235 << 8])
    }

    func testPerceptualProxyLumaPlaneDownshiftUsesLookup() {
        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let source: [UInt16] = [64 << 6, 512 << 6, 940 << 6, 1023 << 6]
        var destination = [UInt8](repeating: 0, count: source.count)
        source.withUnsafeBytes { src in
            destination.withUnsafeMutableBytes { dst in
                XCTAssertTrue(FrameGenerationSource.downshiftP010LumaToPerceptualProxy(
                    src: src.baseAddress!, srcStride: source.count * 2,
                    dst: dst.baseAddress!, dstStride: source.count,
                    width: source.count, height: 1))
            }
        }
        XCTAssertEqual(destination, [table[64], table[512], table[940], table[1023]])
    }

    func testPerceptualProxyBufferUpshiftRestoresLumaAndChroma() {
        let width = 2
        let height = 2
        var proxy: CVPixelBuffer?
        let proxyStatus = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            FrameGenerationSource.eightBit420v, nil, &proxy)
        XCTAssertEqual(proxyStatus, kCVReturnSuccess)
        var destination: CVPixelBuffer?
        let destinationStatus = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            FrameGenerationSource.tenBit420v, nil, &destination)
        XCTAssertEqual(destinationStatus, kCVReturnSuccess)
        guard let proxy, let destination else { return }

        CVPixelBufferLockBaseAddress(proxy, [])
        if let luma = CVPixelBufferGetBaseAddressOfPlane(proxy, 0) {
            for x in 0..<width { luma.assumingMemoryBound(to: UInt8.self)[x] = 176 }
        }
        if let chroma = CVPixelBufferGetBaseAddressOfPlane(proxy, 1) {
            for x in 0..<width { chroma.assumingMemoryBound(to: UInt8.self)[x] = 128 }
        }
        CVPixelBufferUnlockBaseAddress(proxy, [])

        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
            src: proxy, previousRaw: nil, currentRaw: nil, to: destination))

        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        CVPixelBufferLockBaseAddress(destination, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(destination, .readOnly) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(destination, 0)?
            .assumingMemoryBound(to: UInt16.self)
        let chroma = CVPixelBufferGetBaseAddressOfPlane(destination, 1)?
            .assumingMemoryBound(to: UInt16.self)
        XCTAssertNotNil(luma)
        XCTAssertNotNil(chroma)
        XCTAssertEqual(luma?[0], inverse[176])
        XCTAssertEqual(chroma?[0], UInt16(128) << 8)
    }


    private func makePixelBuffer(width: Int, height: Int, format: UInt32) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, nil, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        return buffer
    }

    private func fillUInt8Plane(_ buffer: CVPixelBuffer, plane: Int,
                                samplesPerRow: Int, rows: Int,
                                value: (Int, Int) -> UInt8) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else {
            XCTFail("missing plane \(plane)")
            return
        }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
        let row = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<rows {
            let samples = row.advanced(by: y * stride)
            for x in 0..<samplesPerRow { samples[x] = value(x, y) }
        }
    }

    private func fillUInt16Plane(_ buffer: CVPixelBuffer, plane: Int,
                                 samplesPerRow: Int, rows: Int,
                                 value: (Int, Int) -> UInt16) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else {
            XCTFail("missing plane \(plane)")
            return
        }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) / MemoryLayout<UInt16>.stride
        let row = base.assumingMemoryBound(to: UInt16.self)
        for y in 0..<rows {
            let samples = row.advanced(by: y * stride)
            for x in 0..<samplesPerRow { samples[x] = value(x, y) }
        }
    }

    private func readUInt16Plane(_ buffer: CVPixelBuffer, plane: Int,
                                 samplesPerRow: Int, rows: Int) -> [UInt16] {
        var result = [UInt16](repeating: 0, count: samplesPerRow * rows)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else {
            XCTFail("missing plane \(plane)")
            return result
        }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) / MemoryLayout<UInt16>.stride
        let row = base.assumingMemoryBound(to: UInt16.self)
        for y in 0..<rows {
            let samples = row.advanced(by: y * stride)
            for x in 0..<samplesPerRow { result[y * samplesPerRow + x] = samples[x] }
        }
        return result
    }

    func testNativeRawStaticPixelsUseExactTenBitMean() {
        let width = 32
        let height = 8
        guard let proxy = makePixelBuffer(width: width, height: height,
                                          format: FrameGenerationSource.eightBit420v),
              let previous = makePixelBuffer(width: width, height: height,
                                             format: FrameGenerationSource.tenBit420v),
              let current = makePixelBuffer(width: width, height: height,
                                            format: FrameGenerationSource.tenBit420v),
              let destination = makePixelBuffer(width: width, height: height,
                                                format: FrameGenerationSource.tenBit420v) else {
            XCTFail("pixel buffer allocation failed")
            return
        }
        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { _, _ in 176 }
        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 128 }
        fillUInt16Plane(previous, plane: 0, samplesPerRow: width, rows: height) { _, _ in 600 << 6 }
        fillUInt16Plane(current, plane: 0, samplesPerRow: width, rows: height) { _, _ in 604 << 6 }
        fillUInt16Plane(previous, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }
        fillUInt16Plane(current, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 514 << 6 }

        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
            src: proxy, previousRaw: previous, currentRaw: current, to: destination))

        let luma = readUInt16Plane(destination, plane: 0, samplesPerRow: width, rows: height)
        XCTAssertEqual(luma[0], 602 << 6)
        XCTAssertEqual(luma[width - 1], 602 << 6)
        let chroma = readUInt16Plane(destination, plane: 1, samplesPerRow: width, rows: height / 2)
        XCTAssertEqual(chroma[0], 513 << 6)
    }

    func testNativeRawMotionPixelsSmoothQuantizationJitterButPreserveSharpEdges() {
        let width = 32
        let height = 16
        let centerX = 16
        let centerY = 8
        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        func proxyCode(_ code: Int) -> UInt8 { forward[code] }
        func restoredCode(_ code: Int) -> Int { Int(inverse[Int(forward[code])] >> 6) }
        guard let proxy = makePixelBuffer(width: width, height: height,
                                          format: FrameGenerationSource.eightBit420v),
              let previous = makePixelBuffer(width: width, height: height,
                                             format: FrameGenerationSource.tenBit420v),
              let current = makePixelBuffer(width: width, height: height,
                                            format: FrameGenerationSource.tenBit420v),
              let destination = makePixelBuffer(width: width, height: height,
                                                format: FrameGenerationSource.tenBit420v) else {
            XCTFail("pixel buffer allocation failed")
            return
        }

        let proxyCenter = proxyCode(600)
        let proxyJitter = proxyCode(604)
        let proxyEdge = proxyCode(700)
        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { x, y in
            if x == centerX, y == centerY { return proxyCenter }
            if y == centerY, x == centerX - 1 || x == centerX + 1 { return proxyJitter }
            if x == centerX, y == centerY - 1 { return proxyJitter }
            if x == centerX, y == centerY + 1 { return proxyEdge }
            return proxyCenter
        }
        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 128 }
        fillUInt16Plane(previous, plane: 0, samplesPerRow: width, rows: height) { _, _ in 500 << 6 }
        fillUInt16Plane(current, plane: 0, samplesPerRow: width, rows: height) { _, _ in 700 << 6 }
        fillUInt16Plane(previous, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }
        fillUInt16Plane(current, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }

        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
            src: proxy, previousRaw: previous, currentRaw: current, to: destination))

        let luma = readUInt16Plane(destination, plane: 0, samplesPerRow: width, rows: height)
        let center = Int(luma[centerY * width + centerX] >> 6)
        let border = Int(luma[centerY * width] >> 6)
        let jitter = restoredCode(604)
        let expected = (restoredCode(600) + jitter + jitter + jitter + 2) / 4
        XCTAssertEqual(center, expected)
        XCTAssertEqual(border, restoredCode(600))
        XCTAssertLessThan(center, restoredCode(700) - 30)
    }

    func testNativeRawFallbackUsesInverseLUTWithoutRawFrames() {
        let width = 2
        let height = 2
        guard let proxy = makePixelBuffer(width: width, height: height,
                                          format: FrameGenerationSource.eightBit420v),
              let destination = makePixelBuffer(width: width, height: height,
                                                format: FrameGenerationSource.tenBit420v) else {
            XCTFail("pixel buffer allocation failed")
            return
        }
        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { _, _ in 176 }
        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 128 }

        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
            src: proxy, previousRaw: nil, currentRaw: nil, to: destination))

        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        let luma = readUInt16Plane(destination, plane: 0, samplesPerRow: width, rows: height)
        XCTAssertEqual(luma[0], inverse[176])
    }

    func testNativeRawBlendAtDeltaTwelveUsesFiftyPercentMix() {
        let width = 32
        let height = 8
        let centerX = 16
        let centerY = 4
        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
        let proxyByte = forward[620]
        let vtCode = Int(inverse[Int(proxyByte)] >> 6)
        guard let proxy = makePixelBuffer(width: width, height: height,
                                          format: FrameGenerationSource.eightBit420v),
              let previous = makePixelBuffer(width: width, height: height,
                                             format: FrameGenerationSource.tenBit420v),
              let current = makePixelBuffer(width: width, height: height,
                                            format: FrameGenerationSource.tenBit420v),
              let destination = makePixelBuffer(width: width, height: height,
                                                format: FrameGenerationSource.tenBit420v) else {
            XCTFail("pixel buffer allocation failed")
            return
        }
        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { _, _ in proxyByte }
        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 128 }
        fillUInt16Plane(previous, plane: 0, samplesPerRow: width, rows: height) { _, _ in 600 << 6 }
        fillUInt16Plane(current, plane: 0, samplesPerRow: width, rows: height) { _, _ in 612 << 6 }
        fillUInt16Plane(previous, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }
        fillUInt16Plane(current, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }

        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
            src: proxy, previousRaw: previous, currentRaw: current, to: destination))

        let nativeMean = (600 + 612 + 1) >> 1
        let weight = 12 - 4
        let expected = ((nativeMean * (16 - weight) + vtCode * weight + 8) >> 4) << 6
        let luma = readUInt16Plane(destination, plane: 0, samplesPerRow: width, rows: height)
        XCTAssertEqual(luma[centerY * width + centerX], UInt16(expected))
        XCTAssertEqual(luma[0], UInt16(expected))
    }

    func testNativeRawChromaMotionDequantizesAndSmoothsEightBitSteps() {
        let width = 32
        let height = 16
        let centerX = 16
        let centerY = 4
        let center: UInt8 = 132
        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        guard let proxy = makePixelBuffer(width: width, height: height,
                                          format: FrameGenerationSource.eightBit420v),
              let previous = makePixelBuffer(width: width, height: height,
                                             format: FrameGenerationSource.tenBit420v),
              let current = makePixelBuffer(width: width, height: height,
                                            format: FrameGenerationSource.tenBit420v),
              let destination = makePixelBuffer(width: width, height: height,
                                                format: FrameGenerationSource.tenBit420v) else {
            XCTFail("pixel buffer allocation failed")
            return
        }
        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { _, _ in forward[600] }
        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { x, y in
            if x == centerX, y == centerY { return center }
            if x == centerX - 1 || x == centerX + 1 { return 134 }
            if x == centerX, y == centerY - 1 || y == centerY + 1 { return 131 }
            return center
        }
        fillUInt16Plane(previous, plane: 0, samplesPerRow: width, rows: height) { _, _ in 600 << 6 }
        fillUInt16Plane(current, plane: 0, samplesPerRow: width, rows: height) { _, _ in 600 << 6 }
        fillUInt16Plane(previous, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 500 << 6 }
        fillUInt16Plane(current, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 524 << 6 }

        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
            src: proxy, previousRaw: previous, currentRaw: current, to: destination))

        let centerCode = Int(center) << 2
        let expected = (centerCode + 536 + 536 + 524 + 524 + 2) / 5
        let chroma = readUInt16Plane(destination, plane: 1, samplesPerRow: width, rows: height / 2)
        XCTAssertEqual(chroma[centerY * width + centerX], UInt16(expected << 6))
        XCTAssertNotEqual(chroma[centerY * width + centerX], UInt16(center) << 8)
    }
}
```

## Full tracked diff: FrameInterpolator.swift and Renderer.swift

```diff
diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
index 53c5939..cabbb96 100644
--- a/Sources/PS5Stream/FrameInterpolator.swift
+++ b/Sources/PS5Stream/FrameInterpolator.swift
@@ -7,10 +7,11 @@ import QuartzCore
 
 /// Optional 60→120 Hz frame generation through VideoToolbox's low-latency frame interpolator.
 ///
-/// Input is one 1080p NV12 frame every 16.67 ms. The interpolator produces the missing
-/// `T(n-0.5)` picture and the renderer presents `[T(n-0.5), T(n)]` on successive display beats.
-/// The class owns the VideoToolbox session and the aligned pools; the renderer only sees an
-/// `Output` pair and never touches VideoToolbox on the decode thread.
+/// Input is one 1080p 8-bit NV12 or 10-bit x420 frame every 16.67 ms. The interpolator
+/// produces the missing `T(n-0.5)` picture and the renderer presents `[T(n-0.5), T(n)]`
+/// on successive display beats. The class owns the VideoToolbox session and the aligned
+/// pools; the renderer only sees an `Output` pair and never touches VideoToolbox on the
+/// decode thread.
 final class FrameInterpolator {
     struct Output {
         let interpolated: CVPixelBuffer
@@ -18,6 +19,7 @@ final class FrameInterpolator {
         let interpolatedPTS: CMTime
         let realPTS: CMTime
         let realReceivedAt: CFTimeInterval
+        let isInterpolated: Bool
     }
 
     var onOutput: ((Output) -> Void)?
@@ -30,7 +32,9 @@ final class FrameInterpolator {
     private var config: VTLowLatencyFrameInterpolationConfiguration?
     private var sourcePool: CVPixelBufferPool?
     private var destinationPool: CVPixelBufferPool?
+    private var hdrOutputPool: CVPixelBufferPool?
     private var previousBuffer: CVPixelBuffer?
+    private var previousRawBuffer: CVPixelBuffer?
     private var previousPTS: CMTime?
     private var lastDecodeAt: CFTimeInterval = 0
     private var busy = false
@@ -38,12 +42,15 @@ final class FrameInterpolator {
     private var active = false
     private var lastPairLogAt: CFTimeInterval = 0
     private(set) var lastLatencyMs: Double = 0
+
+    private var staticBypass = 0
+    private var lastStaticLogAt: CFTimeInterval = 0
+    private var lastAttachmentLogAt: CFTimeInterval = 0
     private var queuedFrame: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval, receivedAt: CFTimeInterval)?
-    private var queuedPrevious: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval)?
+    private var queuedPrevious: (buffer: CVPixelBuffer, raw: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval)?
 
     private let width = 1920
     private let height = 1080
-    private let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
 
     var isActive: Bool {
         lock.lock()
@@ -61,7 +68,7 @@ final class FrameInterpolator {
         isActive
             && CVPixelBufferGetWidth(pixelBuffer) == width
             && CVPixelBufferGetHeight(pixelBuffer) == height
-            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
     }
 
     @discardableResult
@@ -106,6 +113,7 @@ final class FrameInterpolator {
         self.sourcePool = sourcePool
         self.destinationPool = destinationPool
         self.previousBuffer = nil
+        self.previousRawBuffer = nil
         self.previousPTS = nil
         self.lastDecodeAt = 0
         self.busy = false
@@ -129,8 +137,10 @@ final class FrameInterpolator {
         }
         if busy {
             if let old = queuedFrame {
-                queuedPrevious = (old.buffer, old.pts, old.decodedAt)
-                previousBuffer = old.buffer
+                let previousProxy = adaptSourceLocked(old.buffer) ?? old.buffer
+                queuedPrevious = (previousProxy, old.buffer, old.pts, old.decodedAt)
+                previousBuffer = previousProxy
+                previousRawBuffer = old.buffer
                 previousPTS = old.pts
                 lastDecodeAt = old.decodedAt
                 queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
@@ -162,22 +172,37 @@ final class FrameInterpolator {
         queuedPrevious = nil
         generation += 1
         previousBuffer = nil
+        previousRawBuffer = nil
         previousPTS = nil
         lastDecodeAt = 0
         let processor = self.processor
         self.processor = nil
         self.config = nil
         self.sourcePool = nil
+        self.hdrOutputPool = nil
         self.destinationPool = nil
         lock.unlock()
         processor?.endSession()
         print("fi: session stopped")
     }
 
+    func reset() {
+        lock.lock()
+        previousBuffer = nil
+        previousRawBuffer = nil
+        previousPTS = nil
+        lastDecodeAt = 0
+        queuedFrame = nil
+        queuedPrevious = nil
+        busy = false
+        generation += 1
+        lock.unlock()
+    }
+
     private func canAcceptLocked(_ pixelBuffer: CVPixelBuffer) -> Bool {
         CVPixelBufferGetWidth(pixelBuffer) == width
             && CVPixelBufferGetHeight(pixelBuffer) == height
-            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
     }
 
     private func process(_ pixelBuffer: CVPixelBuffer, pts: CMTime,
@@ -186,6 +211,7 @@ final class FrameInterpolator {
         lock.lock()
         let isCurrent = active && generation == self.generation
         let previous = previousBuffer
+        let previousRawForUpshift = previousRawBuffer
         let previousPTS = self.previousPTS
         let gap = lastDecodeAt > 0 ? decodedAt - lastDecodeAt : 0
         lock.unlock()
@@ -196,33 +222,61 @@ final class FrameInterpolator {
 
         let source = adaptSource(pixelBuffer)
         let sourceForCompare = source ?? pixelBuffer
+        let isHDRSource = UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)) == FrameGenerationSource.tenBit420v
         guard let previous else {
             lock.lock()
             previousBuffer = sourceForCompare
+            previousRawBuffer = pixelBuffer
+            self.previousPTS = pts
+            lastDecodeAt = decodedAt
+            lock.unlock()
+            onRealOnly?(pixelBuffer, pts, receivedAt)
+            finish(generation: generation)
+            return
+        }
+
+        let sad = lumaSAD(previous, sourceForCompare)
+        let shouldInterpolate = FrameGenerationPlan.shouldInterpolate(
+            previous: previousPTS?.seconds ?? decodedAt - gap,
+            current: decodedAt,
+            sad: sad)
+
+        guard shouldInterpolate else {
+            lock.lock()
+            previousBuffer = sourceForCompare
+            previousRawBuffer = pixelBuffer
             self.previousPTS = pts
             lastDecodeAt = decodedAt
+            if sad < FrameGenerationPlan.minimumMotionThreshold {
+                staticBypass += 1
+            }
+            let staticBypassCount = staticBypass
+            let now = CACurrentMediaTime()
+            var logStaticBypass = false
+            if now - lastStaticLogAt > 5 {
+                lastStaticLogAt = now
+                staticBypass = 0
+                logStaticBypass = true
+            }
             lock.unlock()
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            if logStaticBypass {
+                print(String(format: "fi: static bypass %d (sad %.3f)", staticBypassCount, sad))
+            }
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
 
         lock.lock()
         previousBuffer = sourceForCompare
+        previousRawBuffer = pixelBuffer
         self.previousPTS = pts
         lastDecodeAt = decodedAt
         lock.unlock()
 
-        let sad = lumaSAD(previous, sourceForCompare)
-        guard FrameGenerationPlan.shouldInterpolate(previous: previousPTS?.seconds ?? decodedAt - gap,
-                                                     current: decodedAt,
-                                                     sad: sad) else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
-            finish(generation: generation)
-            return
-        }
+
         guard let destination = destinationBuffer() else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -241,7 +295,7 @@ final class FrameInterpolator {
                 interpolationPhase: [0.5],
                 destinationFrames: [destinationFrame]),
               let processor = currentProcessor() else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -253,21 +307,52 @@ final class FrameInterpolator {
             self.lock.lock()
             self.lastLatencyMs = ms
             let stillCurrent = self.active && generation == self.generation
+            let staticBypassCount = self.staticBypass
+            self.staticBypass = 0
             self.lock.unlock()
             self.onTiming?(ms)
             if error == nil, stillCurrent {
-                self.copyAttachments(from: sourceForCompare, to: destination)
-                let now = CACurrentMediaTime()
-                if now - self.lastPairLogAt > 5 {
-                    self.lastPairLogAt = now
-                    print(String(format: "fi: interpolated %.2f ms (sad %.3f)", ms, sad))
+                var interpolated = destination
+                var attachmentSource = sourceForCompare
+                var upshiftFailed = false
+                if isHDRSource {
+                    if let hdrDestination = self.hdrOutputBuffer(),
+                       FrameGenerationSource.upshiftPerceptualProxyToP010(
+                        src: destination, previousRaw: previousRawForUpshift,
+                        currentRaw: pixelBuffer, to: hdrDestination) {
+                        interpolated = hdrDestination
+                        attachmentSource = pixelBuffer
+                    } else {
+                        upshiftFailed = true
+                    }
+                }
+                if upshiftFailed {
+                    self.copyAttachments(from: sourceForCompare, to: destination)
+                    self.onRealOnly?(pixelBuffer, pts, receivedAt)
+                } else {
+                    self.copyAttachments(from: attachmentSource, to: interpolated)
+                    let attachmentsValid = self.colorAttachmentsMatch(attachmentSource, interpolated)
+                    if !attachmentsValid && CACurrentMediaTime() - self.lastAttachmentLogAt > 5 {
+                        self.lastAttachmentLogAt = CACurrentMediaTime()
+                        print("fi: warning: VT output colour attachments differ from source")
+                    }
+                    let now = CACurrentMediaTime()
+                    if now - self.lastPairLogAt > 5 {
+                        self.lastPairLogAt = now
+                        print(String(format: "fi: interpolated %.2f ms (sad %.3f, attachments %@, staticBypass %d, hdr %d)",
+                                     ms, sad, attachmentsValid ? "ok" : "mismatch", staticBypassCount, isHDRSource ? 1 : 0))
+                    }
+                    if attachmentsValid {
+                        self.onOutput?(Output(interpolated: interpolated, real: pixelBuffer,
+                                              interpolatedPTS: destinationPTS, realPTS: pts,
+                                              realReceivedAt: receivedAt, isInterpolated: true))
+                    } else {
+                        self.onRealOnly?(pixelBuffer, pts, receivedAt)
+                    }
                 }
-                self.onOutput?(Output(interpolated: destination, real: sourceForCompare,
-                                      interpolatedPTS: destinationPTS, realPTS: pts,
-                                      realReceivedAt: receivedAt))
             } else {
                 if let error { print("fi: process failed: \(error)") }
-                self.onRealOnly?(sourceForCompare, pts, receivedAt)
+                self.onRealOnly?(pixelBuffer, pts, receivedAt)
             }
             self.finish(generation: generation)
         }
@@ -287,6 +372,7 @@ final class FrameInterpolator {
             if let queuedFrame {
                 if let queuedPrevious {
                     previousBuffer = queuedPrevious.buffer
+                    previousRawBuffer = queuedPrevious.raw
                     previousPTS = queuedPrevious.pts
                     lastDecodeAt = queuedPrevious.decodedAt
                     self.queuedPrevious = nil
@@ -340,21 +426,54 @@ final class FrameInterpolator {
         return pixelBuffer
     }
 
-    /// The decoder already produces an IOSurface-backed 1920×1080 420v buffer. Copying it
-    /// through the source pool costs a full-frame memcpy on every submit, so use it directly
-    /// when it has the advertised geometry/format; the destination pool still supplies the
-    /// hardware-aligned output buffer that must be 1088-row padded.
+    /// 10-bit `x420` output for HDR interpolation. The VT destination is an 8-bit perceptual
+    /// proxy; the interpolated picture is upshifted back to native P010 before Renderer.
+    private func hdrOutputBuffer() -> CVPixelBuffer? {
+        lock.lock()
+        if hdrOutputPool == nil {
+            let attributes: [String: Any] = [
+                kCVPixelBufferWidthKey as String: width,
+                kCVPixelBufferHeightKey as String: height,
+                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
+                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
+            ]
+            hdrOutputPool = makePool(attributes, label: "hdr output")
+        }
+        let pool = hdrOutputPool
+        lock.unlock()
+        guard let pool else { return nil }
+        var pixelBuffer: CVPixelBuffer?
+        let aux: [String: Any] = [
+            kCVPixelBufferPoolAllocationThresholdKey as String: 8,
+        ]
+        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
+            kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
+        guard result == kCVReturnSuccess else { return nil }
+        return pixelBuffer
+    }
+
+    /// The decoder already produces an IOSurface-backed 1920×1080 420v/x420 buffer. Copying
+    /// a matching 420v buffer through the source pool costs a full-frame memcpy on every submit,
+    /// so use it directly. HDR x420 frames are converted to the 8-bit perceptual proxy once,
+    /// while the original 10-bit buffer is retained separately for static restoration.
     private func adaptSource(_ source: CVPixelBuffer) -> CVPixelBuffer? {
-        if CVPixelBufferGetPixelFormatType(source) == format,
+        lock.lock()
+        defer { lock.unlock() }
+        return adaptSourceLocked(source)
+    }
+
+    private func adaptSourceLocked(_ source: CVPixelBuffer) -> CVPixelBuffer? {
+        let sourceFormat = UInt32(CVPixelBufferGetPixelFormatType(source))
+        if sourceFormat == FrameGenerationSource.eightBit420v,
            CVPixelBufferGetWidth(source) == width,
            CVPixelBufferGetHeight(source) == height,
            CVPixelBufferGetBytesPerRowOfPlane(source, 0) >= width {
             return source
         }
-        lock.lock()
-        let pool = sourcePool
-        lock.unlock()
-        guard let pool else { return nil }
+        guard FrameGenerationSource.isSupported(sourceFormat),
+              CVPixelBufferGetWidth(source) == width,
+              CVPixelBufferGetHeight(source) == height,
+              let pool = sourcePool else { return nil }
         var pixelBuffer: CVPixelBuffer?
         let aux: [String: Any] = [
             kCVPixelBufferPoolAllocationThresholdKey as String: 8,
@@ -362,14 +481,55 @@ final class FrameInterpolator {
         let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
             kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
         guard result == kCVReturnSuccess, let pixelBuffer else { return nil }
-        guard copy420(source, to: pixelBuffer) else { return nil }
+        let converted: Bool
+        if FrameGenerationSource.needsDownshift(sourceFormat) {
+            converted = downshiftTenBit420v(source, to: pixelBuffer)
+        } else {
+            converted = copy420(source, to: pixelBuffer)
+        }
+        guard converted else { return nil }
         copyAttachments(from: source, to: pixelBuffer)
         return pixelBuffer
     }
 
+    private func downshiftTenBit420v(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
+        let sourceFormat = UInt32(CVPixelBufferGetPixelFormatType(source))
+        let destinationFormat = UInt32(CVPixelBufferGetPixelFormatType(destination))
+        guard FrameGenerationSource.needsDownshift(sourceFormat),
+              destinationFormat == FrameGenerationSource.eightBit420v else { return false }
+        CVPixelBufferLockBaseAddress(source, .readOnly)
+        CVPixelBufferLockBaseAddress(destination, [])
+        defer {
+            CVPixelBufferUnlockBaseAddress(destination, [])
+            CVPixelBufferUnlockBaseAddress(source, .readOnly)
+        }
+        for plane in 0..<2 {
+            guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
+                  let dst = CVPixelBufferGetBaseAddressOfPlane(destination, plane) else { return false }
+            let samplesPerRow = FrameGenerationSource.p010SamplesPerRow(plane: plane, width: width)
+            let rows = FrameGenerationSource.p010Rows(plane: plane, height: height)
+            let srcStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
+            let dstStride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane)
+            // HDR luma uses the perceptual proxy so VT sees gamma-like contrast. Chroma keeps
+            // the old rounded SIMD conversion.
+            let ok = plane == 0
+                ? FrameGenerationSource.downshiftP010LumaToPerceptualProxy(
+                    src: src, srcStride: srcStride,
+                    dst: dst, dstStride: dstStride,
+                    width: samplesPerRow, height: rows)
+                : FrameGenerationSource.downshiftP010Plane(
+                    src: src, srcStride: srcStride,
+                    dst: dst, dstStride: dstStride,
+                    width: samplesPerRow, height: rows)
+            guard ok else { return false }
+        }
+        return true
+    }
+
     private func copy420(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
-        guard CVPixelBufferGetPixelFormatType(source) == format,
-              CVPixelBufferGetPixelFormatType(destination) == format else { return false }
+        let proxyFormat = UInt32(FrameGenerationSource.eightBit420v)
+        guard CVPixelBufferGetPixelFormatType(source) == proxyFormat,
+              CVPixelBufferGetPixelFormatType(destination) == proxyFormat else { return false }
         CVPixelBufferLockBaseAddress(source, .readOnly)
         CVPixelBufferLockBaseAddress(destination, [])
         defer {
@@ -391,24 +551,37 @@ final class FrameInterpolator {
     }
 
     private func copyAttachments(from source: CVPixelBuffer, to destination: CVPixelBuffer) {
-        let keys: [CFString] = [
-            kCVImageBufferYCbCrMatrixKey,
-            kCVImageBufferTransferFunctionKey,
-            kCVImageBufferColorPrimariesKey,
-            kCVImageBufferChromaLocationTopFieldKey,
-        ]
-        for key in keys {
+        for key in Self.colorAttachmentKeys {
             if let value = CVBufferCopyAttachment(source, key, nil) {
                 CVBufferSetAttachment(destination, key, value, .shouldPropagate)
             }
         }
     }
 
+    private func colorAttachmentsMatch(_ source: CVPixelBuffer, _ destination: CVPixelBuffer) -> Bool {
+        for key in Self.colorAttachmentKeys {
+            let lhs = CVBufferCopyAttachment(source, key, nil)
+            let rhs = CVBufferCopyAttachment(destination, key, nil)
+            if (lhs == nil) != (rhs == nil) { return false }
+            if let lhs, let rhs, !CFEqual(lhs, rhs) { return false }
+        }
+        return true
+    }
+
+    private static let colorAttachmentKeys: [CFString] = [
+        kCVImageBufferYCbCrMatrixKey,
+        kCVImageBufferTransferFunctionKey,
+        kCVImageBufferColorPrimariesKey,
+        kCVImageBufferChromaLocationTopFieldKey,
+        kCVImageBufferMasteringDisplayColorVolumeKey,
+        kCVImageBufferContentLightLevelInfoKey,
+    ]
+
     private func lumaSAD(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
         guard CVPixelBufferGetWidth(a) == width, CVPixelBufferGetHeight(a) == height,
               CVPixelBufferGetWidth(b) == width, CVPixelBufferGetHeight(b) == height,
-              CVPixelBufferGetPixelFormatType(a) == format,
-              CVPixelBufferGetPixelFormatType(b) == format else { return 1 }
+              CVPixelBufferGetPixelFormatType(a) == FrameGenerationSource.eightBit420v,
+              CVPixelBufferGetPixelFormatType(b) == FrameGenerationSource.eightBit420v else { return 1 }
         CVPixelBufferLockBaseAddress(a, .readOnly)
         CVPixelBufferLockBaseAddress(b, .readOnly)
         defer {
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 775ae16..0cc44cd 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -174,6 +174,7 @@ final class RenderView: NSView {
         let buffer: CVPixelBuffer
         let decodeAt: CFTimeInterval
         let trace: FrameTrace
+        let isInterpolated: Bool
         var emittedAt: CFTimeInterval = 0
         var submittedAt: CFTimeInterval { decodeAt }
     }
@@ -183,6 +184,7 @@ final class RenderView: NSView {
         let out: (width: Int, height: Int)
         let view: (x: Int, y: Int, width: Int, height: Int)
         let mode: UpscalingMode
+        let isInterpolated: Bool
     }
     /// Decoded frames waiting for a screen refresh. Wi-Fi delivers frames in bursts, so keeping
     /// only the newest one threw away the first of every pair; a short queue shows both on
@@ -324,7 +326,7 @@ final class RenderView: NSView {
             let count = FrameGenerationPlan.realOnlyOutputCount(
                 frameGenerationActive: generationActive)
             for _ in 0..<count {
-                self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
+                self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace, isInterpolated: false)
             }
         }
         if frameGeneration { _ = frameInterpolator.start() }
@@ -1131,7 +1133,7 @@ final class RenderView: NSView {
                                      receivedAt: receivedAt > 0 ? receivedAt : decodeAt)
             return
         }
-        enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace)
+        enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace, isInterpolated: false)
     }
 
     private func enqueueInterpolated(_ output: FrameInterpolator.Output) {
@@ -1139,12 +1141,13 @@ final class RenderView: NSView {
         let interpolatedTrace = FrameTrace(receivedAt: receivedAt,
                                            decodedAt: output.interpolatedPTS.seconds)
         enqueue(output.interpolated, decodeAt: output.interpolatedPTS.seconds,
-                trace: interpolatedTrace)
+                trace: interpolatedTrace, isInterpolated: output.isInterpolated)
         let realTrace = FrameTrace(receivedAt: receivedAt, decodedAt: output.realPTS.seconds)
-        enqueue(output.real, decodeAt: output.realPTS.seconds, trace: realTrace)
+        enqueue(output.real, decodeAt: output.realPTS.seconds, trace: realTrace, isInterpolated: false)
     }
 
-    private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval, trace: FrameTrace) {
+    private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval, trace: FrameTrace,
+                         isInterpolated: Bool) {
         let now = CACurrentMediaTime()
         trace.markEnqueued(now)
         lock.lock()
@@ -1181,7 +1184,8 @@ final class RenderView: NSView {
             }
         }
         if pending.count + ready.count < queueLimit {
-            pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
+            pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace,
+                                       isInterpolated: isInterpolated, emittedAt: now))
         }
         queuePeak = max(queuePeak, pending.count + ready.count)
         preRenderWake.signal()
@@ -1695,7 +1699,8 @@ final class RenderView: NSView {
         frame.trace.markCommitted(CACurrentMediaTime())
         cb.commit()
         return ReadyFrame(frame: frame, slot: slot, out: (width: outW, height: outH),
-                          view: (x: originX, y: originY, width: viewW, height: viewH), mode: mode)
+                          view: (x: originX, y: originY, width: viewW, height: viewH), mode: mode,
+                          isInterpolated: frame.isInterpolated)
     }
 
     private func presentReady(_ ready: ReadyFrame, drawable: CAMetalDrawable) -> Bool {
@@ -1750,7 +1755,9 @@ final class RenderView: NSView {
         if !exactCopy || hdrDrawable {
             lock.lock()
             let headroom = cachedEDRHeadroom
-            fitSharpness = !exactCopy && ready.mode == .clear ? Float(sharpness) : 0
+            fitSharpness = !exactCopy && ready.mode == .clear
+                ? Float(sharpness) * (hdrDrawable && ready.isInterpolated ? 0.30 : 1.0)
+                : 0
             lock.unlock()
             var fitUniforms = FitUniforms(
                 sharpness: fitSharpness,
@@ -1957,7 +1964,8 @@ final class RenderView: NSView {
             upscaleName = "Off · Catmull \(out.0)×\(out.1)"
         }
         let hdr = hdrActive
-        let frameGenActive = isFrameGenerationActive && !hdrActive
+        let frameGenActive = FrameGenerationPlan.isHUDActive(
+            enabled: frameGeneration, refreshHz: cachedMaxFPS, hdr: hdrActive)
         let fiMs = frameGenActive ? frameInterpolator.currentLatencyMs() : 0
         let pacerHoldNow = pacerHolds
         let pacerHoldDelta = pacerHoldNow - lastPacerHoldSample
```

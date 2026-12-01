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

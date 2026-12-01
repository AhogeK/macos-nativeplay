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

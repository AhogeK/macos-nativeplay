import CoreVideo
import XCTest
@testable import FramePlanning

final class FramePlaneCopyTests: XCTestCase {
    func testCopySkipsRowPaddingBytes() {
        let source: [UInt8] = [1, 2, 3, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                               4, 5, 6, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]

        let copied = source.withUnsafeBytes { raw in
            FramePlaneCopy.bytes(width: 3, height: 2, bytesPerRow: 8, from: raw.baseAddress!)
        }

        XCTAssertEqual(copied, [1, 2, 3, 4, 5, 6])
    }

    func testCopyKeepsBothBytesOfTenBitSamples() {
        let source: [UInt8] = [1, 2, 3, 4, 5, 6, 0xFF, 0xFF,
                               7, 8, 9, 10, 11, 12, 0xFF, 0xFF]

        let copied = source.withUnsafeBytes { raw in
            FramePlaneCopy.bytes(width: 3, height: 2, bytesPerRow: 8, bytesPerSample: 2,
                                 from: raw.baseAddress!)
        }

        XCTAssertEqual(copied, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
    }

    private func makePadded420v(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer
        else { return nil }
        return buffer
    }

    func testCopiedFrameReadsPaddedBiPlanarBufferWithoutTruncatingChroma() throws {
        guard let pb = makePadded420v(width: 8, height: 4) else {
            throw XCTSkip("8-bit biplanar CVPixelBuffer unavailable")
        }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pb, 1)
        XCTAssertGreaterThan(lumaStride, 8)
        XCTAssertGreaterThan(chromaStride, chromaWidth * 2)
        for y in 0..<4 {
            let row = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!
                .advanced(by: y * lumaStride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<8 { row[x] = UInt8(y * 8 + x + 1) }
        }
        for y in 0..<2 {
            let row = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!
                .advanced(by: y * chromaStride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<chromaWidth {
                row[x * 2] = UInt8(y * chromaWidth + x + 65)
                row[x * 2 + 1] = UInt8(y * chromaWidth + x + 129)
            }
        }

        let frame = CopiedFrame(pb)

        XCTAssertEqual(frame?.lumaPixels(), [1, 2, 3, 4, 5, 6, 7, 8,
                                            9, 10, 11, 12, 13, 14, 15, 16,
                                            17, 18, 19, 20, 21, 22, 23, 24,
                                            25, 26, 27, 28, 29, 30, 31, 32])
        XCTAssertEqual(frame?.chromaPixels(), [65, 66, 67, 68, 129, 130, 131, 132,
                                               69, 70, 71, 72, 133, 134, 135, 136])
    }

    func testCopiedFrameShiftsTenBitSamplesBeforeWriting() {
        let luma = CopiedPlane(width: 2, height: 1, sampleBytes: 2,
                               bytes: [0x00, 0x80, 0xC0, 0xFF])
        let chroma = CopiedPlane(width: 1, height: 1, sampleBytes: 4,
                                 bytes: [0x00, 0x80, 0xC0, 0xFF])
        let frame = CopiedFrame(
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            width: 2, height: 2, planes: [luma, chroma])

        XCTAssertEqual(frame?.lumaPixels(), [512, 1023])
        XCTAssertEqual(frame?.chromaPixels(), [512, 1023])
    }
}

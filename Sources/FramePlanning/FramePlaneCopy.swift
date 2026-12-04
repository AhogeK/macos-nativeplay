import CoreVideo
import Foundation

/// Copies tightly packed plane samples from a stride-padded CVPixelBuffer plane.
/// The asynchronous dump path must not retain the source buffer after decoding.
public enum FramePlaneCopy {
    public static func bytes(width: Int, height: Int, bytesPerRow: Int,
                             bytesPerSample: Int = 1,
                             from base: UnsafeRawPointer) -> [UInt8] {
        guard width > 0, height > 0, bytesPerSample > 0 else { return [] }
        let rowBytes = width * bytesPerSample
        guard bytesPerRow >= rowBytes else { return [] }
        var out = [UInt8](repeating: 0, count: rowBytes * height)
        out.withUnsafeMutableBytes { destination in
            guard let target = destination.baseAddress else { return }
            for y in 0..<height {
                memcpy(target.advanced(by: y * rowBytes),
                       base.advanced(by: y * bytesPerRow), rowBytes)
            }
        }
        return out
    }
}

public enum FrameSample {
    /// CoreVideo x420 stores ten-bit codes in the high ten bits of a UInt16 container.
    public static func tenBitCode(_ raw: UInt16) -> UInt16 { raw >> 6 }
}

public struct CopiedPlane {
    public let width: Int
    public let height: Int
    /// Bytes per sample in the tight copy: 1 (8-bit Y), 2 (8-bit CbCr or 10-bit Y),
    /// or 4 (10-bit CbCr).
    public let sampleBytes: Int
    /// Tight row width, never the padded CVPixelBuffer stride.
    public let bytesPerRow: Int
    public let bytes: [UInt8]

    public init(width: Int, height: Int, sampleBytes: Int, bytes: [UInt8]) {
        self.width = width
        self.height = height
        self.sampleBytes = sampleBytes
        self.bytesPerRow = width * sampleBytes
        self.bytes = bytes
    }

    private func read16(at offset: Int, containerBytes: Int) -> UInt16 {
        guard offset >= 0, offset + containerBytes <= bytes.count else { return 0 }
        if containerBytes == 1 { return UInt16(bytes[offset]) }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    public func lumaSample(x: Int, y: Int) -> UInt16 {
        read16(at: y * bytesPerRow + x * sampleBytes, containerBytes: sampleBytes)
    }

    public func chromaPair(x: Int, y: Int) -> (cb: UInt16, cr: UInt16) {
        let offset = y * bytesPerRow + x * sampleBytes
        let containerBytes = sampleBytes / 2
        return (read16(at: offset, containerBytes: containerBytes),
                read16(at: offset + containerBytes, containerBytes: containerBytes))
    }
}

/// Byte-complete snapshot of a biplanar decoded frame. All offsets use tight rows.
public struct CopiedFrame {
    public let pixelFormat: OSType
    public let width: Int
    public let height: Int
    public let planes: [CopiedPlane]

    public init?(pixelFormat: OSType, width: Int, height: Int, planes: [CopiedPlane]) {
        guard planes.count >= 2 else { return nil }
        self.pixelFormat = pixelFormat
        self.width = width
        self.height = height
        self.planes = planes
    }

    public init?(_ pb: CVPixelBuffer) {
        guard CVPixelBufferIsPlanar(pb), CVPixelBufferGetPlaneCount(pb) >= 2 else { return nil }
        let format = CVPixelBufferGetPixelFormatType(pb)
        let tenBit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let bytesPerSample = tenBit ? 2 : 1
        pixelFormat = format
        width = CVPixelBufferGetWidth(pb)
        height = CVPixelBufferGetHeight(pb)

        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        var copied: [CopiedPlane] = []
        for plane in 0..<CVPixelBufferGetPlaneCount(pb) {
            let pw = CVPixelBufferGetWidthOfPlane(pb, plane)
            let ph = CVPixelBufferGetHeightOfPlane(pb, plane)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, plane)
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, plane), stride > 0 else {
                return nil
            }
            // Plane 1 is interleaved CbCr: one column holds two channels.
            let sampleBytes = bytesPerSample * (plane == 1 ? 2 : 1)
            let bytes = FramePlaneCopy.bytes(width: pw, height: ph, bytesPerRow: stride,
                                             bytesPerSample: sampleBytes,
                                             from: UnsafeRawPointer(base))
            copied.append(CopiedPlane(width: pw, height: ph,
                                      sampleBytes: sampleBytes, bytes: bytes))
        }
        planes = copied
    }

    public var isTenBit: Bool {
        pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }

    public func lumaPixels() -> [UInt16] {
        let plane = planes[0]
        var out = [UInt16](repeating: 0, count: plane.width * plane.height)
        for y in 0..<plane.height {
            for x in 0..<plane.width {
                let raw = plane.lumaSample(x: x, y: y)
                out[y * plane.width + x] = isTenBit ? FrameSample.tenBitCode(raw) : raw
            }
        }
        return out
    }
    /// Cb and Cr written side by side, matching the existing PGM dump layout.
    public func chromaPixels() -> [UInt16] {
        let plane = planes[1]
        var out = [UInt16](repeating: 0, count: plane.width * 2 * plane.height)
        for y in 0..<plane.height {
            for x in 0..<plane.width {
                let (cb, cr) = plane.chromaPair(x: x, y: y)
                let cbCode = isTenBit ? FrameSample.tenBitCode(cb) : cb
                let crCode = isTenBit ? FrameSample.tenBitCode(cr) : cr
                out[y * plane.width * 2 + x] = cbCode
                out[y * plane.width * 2 + plane.width + x] = crCode
            }
        }
        return out
    }
}

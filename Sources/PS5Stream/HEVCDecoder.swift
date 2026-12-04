// Hardware HEVC decode of the Annex-B access units libchiaki hands us.

import CoreMedia
import Foundation
import QuartzCore
import VideoToolbox
import FramePlanning

final class HEVCDecoder {
    var onNeedsKeyframe: (() -> Void)?
    var hdrEnabled = false
    var onFrame: ((CVPixelBuffer, CFTimeInterval, CFTimeInterval, UInt64) -> Void)?
    var onPacketStats: ((FramePacketStats) -> UInt64)?
    private(set) var lastDecodeMs = 0.0
    private(set) var samplesIn = 0
    private(set) var framesOut = 0
    private var loggedFormat = false
    private var recovery = DecoderRecoveryPolicy()
    private var lastErrorLogAt: CFTimeInterval = 0
    private var suppressedErrors = 0

    private var vps: Data?, sps: Data?, pps: Data?
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }
    func clearPendingFrameStats() {
        FrameDump.resetPendingStats()
    }

    /// Splits an Annex-B buffer into NAL units (without start codes).
    private func nalUnits(_ buf: UnsafeBufferPointer<UInt8>) -> [UnsafeBufferPointer<UInt8>] {
        var starts: [Int] = []
        let n = buf.count
        var i = 0
        while i + 2 < n {
            if buf[i] == 0, buf[i + 1] == 0, buf[i + 2] == 1 {
                starts.append(i + 3)
                i += 3
            } else {
                i += 1
            }
        }
        var units: [UnsafeBufferPointer<UInt8>] = []
        for (k, s) in starts.enumerated() {
            var e = k + 1 < starts.count ? starts[k + 1] - 3 : n
            while e > s, buf[e - 1] == 0 { e -= 1 }  // a NAL never ends in a zero byte
            if e > s { units.append(UnsafeBufferPointer(rebasing: buf[s..<e])) }
        }
        return units
    }

    private func rebuildSession() -> Bool {
        clearPendingFrameStats()
        guard let vps, let sps, let pps else { return false }
        var fmt: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBytes { v in
            sps.withUnsafeBytes { s in
                pps.withUnsafeBytes { p in
                    let ptrs = [v, s, p].map { $0.bindMemory(to: UInt8.self).baseAddress! }
                    let sizes = [vps.count, sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: nil, parameterSetCount: 3, parameterSetPointers: ptrs,
                        parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil,
                        formatDescriptionOut: &fmt)
                }
            }
        }
        guard status == noErr, let fmt else {
            print("decoder: bad parameter sets (\(status))")
            return false
        }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        // Ask for a plain bi-planar format; otherwise Apple Silicon may hand back
        // lossless-compressed buffers that the renderer does not handle.
        let pixelFormat = hdrEnabled
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attrs = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferPixelFormatTypeKey: pixelFormat,
        ] as CFDictionary
        var s: VTDecompressionSession?
        let err = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: fmt, decoderSpecification: nil,
            imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &s)
        guard err == noErr, let s else {
            print("decoder: could not create session (\(err))")
            return false
        }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = fmt
        session = s
        let d = CMVideoFormatDescriptionGetDimensions(fmt)
        print("decoder: HEVC \(d.width)x\(d.height)")
        if let extensions = CMFormatDescriptionGetExtensions(fmt) as? [String: Any] {
            let primaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] ?? "none"
            let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction as String] ?? "none"
            let matrix = extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] ?? "none"
            print("decoder: format primaries \(primaries) transfer \(transfer) matrix \(matrix)")
        }
        return true
    }

    /// Returns false when the frame could not be decoded (the caller then asks for a keyframe).
    func decode(_ buf: UnsafeBufferPointer<UInt8>, receivedAt: CFTimeInterval = 0) -> Bool {
        var sample = Data()
        var paramsChanged = false
        var nalTypes: [UInt8] = []
        for nal in nalUnits(buf) {
            let type = (nal[0] >> 1) & 0x3f
            nalTypes.append(type)
            switch type {
            case 32, 33, 34:
                let d = Data(nal)
                if type == 32, vps != d { vps = d; paramsChanged = true }
                if type == 33, sps != d { sps = d; paramsChanged = true }
                if type == 34, pps != d { pps = d; paramsChanged = true }
            case 0..<32:  // picture data
                var len = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &len) { sample.append(contentsOf: $0) }
                sample.append(nal)
            default:
                break  // AUD, SEI etc.
            }
        }
        let stats = FramePacketStats.classify(
            nalTypes: nalTypes, bytes: buf.count, receivedAt: Double(receivedAt))
        if recovery.awaitingKeyframe && !stats.isIRAP {
            if paramsChanged || session == nil { _ = rebuildSession() }
            return false
        }
        if paramsChanged || (session == nil && vps != nil) {
            guard rebuildSession() else { return false }
        }
        guard !sample.isEmpty else { return true }  // header-only buffer
        guard let session, let format else { return false }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: sample.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: sample.count, flags: 0,
            blockBufferOut: &block) == noErr, let block
        else {
            return false
        }
        _ = sample.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: sample.count)
        }
        var sb: CMSampleBuffer?
        var size = sample.count
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sb) == noErr, let sb
        else { return false }

        let token = onPacketStats?(stats) ?? 0
        samplesIn += 1
        let t0 = CACurrentMediaTime()
        var ok = false
        var needKeyframe = false
        // No async flag: the handler runs before DecodeFrame returns. Swift imports the
        // output-handler form without sourceFrameRefCon, so the per-decode closure is the token
        // context; one token is captured for exactly one submitted sample.
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sb, flags: [], infoFlagsOut: nil) {
                status, _, image, _, _ in
            if status == noErr, let image {
                let decodedAt = CACurrentMediaTime()
                Stage0Trace.shared.vtDecode(max(0, (decodedAt - t0) * 1000))
                ok = true
                self.recovery.noteIRAP()
                self.recovery.recordSuccess()
                self.framesOut += 1
                if !self.loggedFormat {
                    self.logFirstFrameFormat(image)
                }
                self.onFrame?(image, decodedAt, receivedAt, token)
            } else if status != noErr {
                self.logDecodeError(status)
            }
        }
        if status != noErr || !ok {
            FrameDump.discardPendingStats(token: token)
            if recovery.recordFailure(now: CACurrentMediaTime()) {
                print("decoder: rebuilding session after repeated failures")
                _ = rebuildSession()
                recovery.beginAwaitingKeyframe()
                needKeyframe = true
            }
        }
        lastDecodeMs = (CACurrentMediaTime() - t0) * 1000
        if status == kVTInvalidSessionErr {
            self.session = nil
            recovery.beginAwaitingKeyframe()
            needKeyframe = true
        }
        if needKeyframe { onNeedsKeyframe?() }
        return status == noErr && ok
    }

    private func logFirstFrameFormat(_ image: CVPixelBuffer) {
        loggedFormat = true
        let f = CVPixelBufferGetPixelFormatType(image)
        let bytes: [UInt8] = [
            UInt8((f >> 24) & 0xff), UInt8((f >> 16) & 0xff),
            UInt8((f >> 8) & 0xff), UInt8(f & 0xff),
        ]
        let code = String(bytes: bytes, encoding: .ascii) ?? String(f)
        let tf = CVBufferCopyAttachment(image, kCVImageBufferTransferFunctionKey, nil) as? String ?? "none"
        let prim = CVBufferCopyAttachment(image, kCVImageBufferColorPrimariesKey, nil) as? String ?? "none"
        let matrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, nil) as? String ?? "none"
        let mastering = CVBufferCopyAttachment(image, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil
        let light = CVBufferCopyAttachment(image, kCVImageBufferContentLightLevelInfoKey, nil) != nil
        print("decoder: first frame \(CVPixelBufferGetWidth(image))x\(CVPixelBufferGetHeight(image)) format '\(code)' transfer \(tf) primaries \(prim) matrix \(matrix) mastering \(mastering) contentLight \(light)")
        if f == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange {
            print(rawPlaneSummary(image, code: code))
        }
    }

    private func rawPlaneSummary(_ image: CVPixelBuffer, code: String) -> String {
        guard CVPixelBufferIsPlanar(image) else {
            return "decoder: raw \(code) planar=no"
        }
        let frameW = CVPixelBufferGetWidth(image)
        let frameH = CVPixelBufferGetHeight(image)
        let planes = CVPixelBufferGetPlaneCount(image)
        var lines: [String] = []
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        for plane in 0..<planes {
            let w = CVPixelBufferGetWidthOfPlane(image, plane)
            let h = CVPixelBufferGetHeightOfPlane(image, plane)
            let bpr = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            guard let base = CVPixelBufferGetBaseAddressOfPlane(image, plane), w > 0, h > 0 else {
                lines.append("decoder: raw \(code) plane\(plane) unavailable")
                continue
            }
            let sx = Double(w) / Double(max(frameW, 1))
            let sy = Double(h) / Double(max(frameH, 1))
            let center = (x: Int(Double(frameW) * 0.5 * sx), y: Int(Double(frameH) * 0.5 * sy))
            let dark = (x: Int(Double(frameW) / 6.0 * sx), y: Int(Double(frameH) * 7.0 / 8.0 * sy))
            let centerRange = rawRange(base, bytesPerRow: bpr, width: w, height: h, at: center)
            let darkRange = rawRange(base, bytesPerRow: bpr, width: w, height: h, at: dark)
            let align = Int(bitPattern: base) % 16
            lines.append(String(
                format: "decoder: raw \(code) plane\(plane) \(w)x\(h) bpr=\(bpr) baseAlign16=\(align) center=\(centerRange.min)/0x\(String(centerRange.min, radix: 16))..\(centerRange.max)/0x\(String(centerRange.max, radix: 16)) dark=\(darkRange.min)/0x\(String(darkRange.min, radix: 16))..\(darkRange.max)/0x\(String(darkRange.max, radix: 16))",
                locale: nil))
            if plane == 0 {
                let x0 = Int(Double(frameW) * 0.72 * sx)
                let x1 = Int(Double(frameW) * 0.82 * sx)
                let y0 = Int(Double(frameH) * 0.60 * sy)
                let y1 = Int(Double(frameH) * 0.75 * sy)
                let star = rawRangeRect(base, bytesPerRow: bpr, width: w, height: h,
                                        x0: x0, y0: y0, x1: x1, y1: y1)
                lines.append(String(
                    format: "decoder: raw \(code) starRegion x=%d..%d y=%d..%d Y=%u/0x%04X..%u/0x%04X",
                    locale: nil, x0, x1, y0, y1, star.min, star.min, star.max, star.max))
            }
            if plane == 0 {
                func pq(_ raw: UInt16) -> Double {
                    max(0, Double(raw) / 64.0 - 64.0) / 876.0
                }
                let cLo = pq(centerRange.min), cHi = pq(centerRange.max)
                let dLo = pq(darkRange.min), dHi = pq(darkRange.max)
                lines.append(String(format:
                    "decoder: raw \(code) Y PQ center=%.4f..%.4f nits=%.3f..%.3f dark=%.4f..%.4f nits=%.3f..%.3f",
                    cLo, cHi,
                    HDRColor.pqEOTFNormalized(cLo) * HDRColor.peakNits,
                    HDRColor.pqEOTFNormalized(cHi) * HDRColor.peakNits,
                    dLo, dHi,
                    HDRColor.pqEOTFNormalized(dLo) * HDRColor.peakNits,
                    HDRColor.pqEOTFNormalized(dHi) * HDRColor.peakNits))
                let x0 = Int(Double(frameW) * 0.72 * sx)
                let x1 = Int(Double(frameW) * 0.82 * sx)
                let y0 = Int(Double(frameH) * 0.60 * sy)
                let y1 = Int(Double(frameH) * 0.75 * sy)
                let star = rawRangeRect(base, bytesPerRow: bpr, width: w, height: h,
                                        x0: x0, y0: y0, x1: x1, y1: y1)
                let sLo = pq(star.min), sHi = pq(star.max)
                lines.append(String(format:
                    "decoder: raw \(code) star PQ=%.4f..%.4f nits=%.3f..%.3f",
                    sLo, sHi,
                    HDRColor.pqEOTFNormalized(sLo) * HDRColor.peakNits,
                    HDRColor.pqEOTFNormalized(sHi) * HDRColor.peakNits))
            }
        }
        return lines.joined(separator: "\n")
    }

    private func rawRange(_ base: UnsafeMutableRawPointer, bytesPerRow: Int,
                          width: Int, height: Int,
                          at point: (x: Int, y: Int)) -> RawSampleRange {
        var samples: [UInt16] = []
        samples.reserveCapacity(25)
        for dy in -2...2 {
            for dx in -2...2 {
                let x = min(max(point.x + dx, 0), width - 1)
                let y = min(max(point.y + dy, 0), height - 1)
                let address = base + y * bytesPerRow + x * MemoryLayout<UInt16>.stride
                samples.append(address.loadUnaligned(as: UInt16.self))
            }
        }
        return RawSampleRange(samples: samples)
    }

    private func rawRangeRect(_ base: UnsafeMutableRawPointer, bytesPerRow: Int,
                              width: Int, height: Int,
                              x0: Int, y0: Int, x1: Int, y1: Int) -> RawSampleRange {
        let loX = min(max(x0, 0), width - 1)
        let hiX = min(max(x1, loX), width - 1)
        let loY = min(max(y0, 0), height - 1)
        let hiY = min(max(y1, loY), height - 1)
        let stepX = max(1, (hiX - loX) / 24)
        let stepY = max(1, (hiY - loY) / 24)
        var samples: [UInt16] = []
        samples.reserveCapacity(625)
        var y = loY
        while y <= hiY {
            var x = loX
            while x <= hiX {
                let address = base + y * bytesPerRow + x * MemoryLayout<UInt16>.stride
                samples.append(address.loadUnaligned(as: UInt16.self))
                x += stepX
            }
            y += stepY
        }
        return RawSampleRange(samples: samples)
    }

    private func logDecodeError(_ status: OSStatus) {
        let now = CACurrentMediaTime()
        if now - lastErrorLogAt >= 1 {
            let suffix = suppressedErrors > 0 ? " (suppressed \(suppressedErrors))" : ""
            print("decoder: frame error \(status)\(suffix)")
            lastErrorLogAt = now
            suppressedErrors = 0
        } else {
            suppressedErrors += 1
        }
    }
}

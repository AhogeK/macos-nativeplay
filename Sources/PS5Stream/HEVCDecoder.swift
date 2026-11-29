// Hardware HEVC decode of the Annex-B access units libchiaki hands us.

import CoreMedia
import Foundation
import QuartzCore
import VideoToolbox
import FramePlanning

final class HEVCDecoder {
    var onNeedsKeyframe: (() -> Void)?
    var hdrEnabled = false
    var onFrame: ((CVPixelBuffer, CFTimeInterval, CFTimeInterval) -> Void)?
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
        var hasIRAP = false
        for nal in nalUnits(buf) {
            let type = (nal[0] >> 1) & 0x3f
            switch type {
            case 32, 33, 34:
                let d = Data(nal)
                if type == 32, vps != d { vps = d; paramsChanged = true }
                if type == 33, sps != d { sps = d; paramsChanged = true }
                if type == 34, pps != d { pps = d; paramsChanged = true }
            case 0..<32:  // picture data
                if (16...21).contains(type) { hasIRAP = true }
                var len = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &len) { sample.append(contentsOf: $0) }
                sample.append(nal)
            default:
                break  // AUD, SEI etc.
            }
        }
        if recovery.awaitingKeyframe && !hasIRAP {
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

        samplesIn += 1
        let t0 = CACurrentMediaTime()
        var ok = false
        // No async flag: the handler runs before DecodeFrame returns.
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: nil) {
            [weak self] status, _, image, _, _ in
            if status == noErr, let image {
                let decodedAt = CACurrentMediaTime()
                ok = true
                guard let self else { return }
                self.recovery.noteIRAP()
                self.recovery.recordSuccess()
                self.framesOut += 1
                if !self.loggedFormat {
                    self.loggedFormat = true
                    let f = CVPixelBufferGetPixelFormatType(image)
                    let code = String((0..<4).map { Character(UnicodeScalar(UInt8((f >> (24 - $0 * 8)) & 0xff))) })
                    let tf = CVBufferCopyAttachment(image, kCVImageBufferTransferFunctionKey, nil) as? String ?? "none"
                    let prim = CVBufferCopyAttachment(image, kCVImageBufferColorPrimariesKey, nil) as? String ?? "none"
                    let matrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, nil) as? String ?? "none"
                    let mastering = CVBufferCopyAttachment(image, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil
                    let light = CVBufferCopyAttachment(image, kCVImageBufferContentLightLevelInfoKey, nil) != nil
                    print("decoder: first frame \(CVPixelBufferGetWidth(image))x\(CVPixelBufferGetHeight(image)) format '\(code)' transfer \(tf) primaries \(prim) matrix \(matrix) mastering \(mastering) contentLight \(light)")
                }
                self.onFrame?(image, decodedAt, receivedAt)
            } else if status != noErr {
                self?.logDecodeError(status)
            }
        }
        lastDecodeMs = (CACurrentMediaTime() - t0) * 1000
        var needKeyframe = false
        if status == kVTInvalidSessionErr {
            self.session = nil
            recovery.beginAwaitingKeyframe()
            needKeyframe = true
        }
        if status != noErr || !ok {
            if recovery.recordFailure(now: CACurrentMediaTime()) {
                print("decoder: rebuilding session after repeated failures")
                _ = rebuildSession()
                recovery.beginAwaitingKeyframe()
                needKeyframe = true
            }
        }
        if needKeyframe { onNeedsKeyframe?() }
        return status == noErr && ok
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

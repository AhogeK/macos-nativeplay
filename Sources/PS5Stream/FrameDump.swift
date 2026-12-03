// Diagnostic dumps of decoded frames. The one-shot path answers "does the source
// already contain the banding?"; the sequence path records a short, continuous
// Gate 0 sample and its packet metadata.
//
// One-shot writes into /tmp/ps5stream-dump-<timestamp>/:
//   d0-attachments.txt  every CVBuffer attachment + format, plane geometry and Y min/max
//   d1-y.pgm            full luma plane, as decoded
//   d1-y-boost.pgm      luma with the dark end stretched 8x, so 1-code steps are visible
//   d1-rows.csv         Y/Cb/Cr along the 25 %, 50 % and 75 % rows
//   d1-cbcr.pgm         Cb and Cr planes side by side
// Sequence writes frame-NNN-y.pgm, frame-NNN-cbcr.pgm and packets.jsonl.

import CoreVideo
import Foundation
import FramePlanning


enum FrameDump {
    private static var armed = false
    private static var sequenceRemaining = 0
    private static var sequenceIndex = 0
    private static var sequenceDirectory: URL?
    private static var pairing = FramePacketPairing()
    private static let lock = NSLock()
    private static let captureQueue = DispatchQueue(
        label: "PS5Stream.FrameDump", qos: .utility)

    static func arm() {
        lock.lock()
        armed = true
        lock.unlock()
        print("dump: armed; the next decoded frame will be written to /tmp/ps5stream-dump-*")
    }

    static func armSequence(count: Int) {
        let bounded = min(max(count, 1), 300)
        let dir = TempArtifacts.newDumpDirectory()
        lock.lock()
        sequenceRemaining = bounded
        sequenceIndex = 1
        sequenceDirectory = dir
        pairing.reset()
        lock.unlock()
        let readme = """
        PS5Stream Gate 0 sequence capture
        requested frames: \(bounded)
        path: \(dir.path)
        started: \(Date())
        files: frame-NNN-y.pgm, frame-NNN-cbcr.pgm, packets.jsonl
        """
        try? readme.write(to: dir.appendingPathComponent("README.txt"),
                          atomically: true, encoding: .utf8)
        print("dump: armed sequence \(bounded); writing \(dir.path)")
    }

    /// Stores stats before decode and returns the token carried through the callback.
    @discardableResult
    static func notePacketStats(_ stats: FramePacketStats) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return pairing.enqueue(stats)
    }

    static func discardPendingStats(token: UInt64) {
        guard token != 0 else { return }
        lock.lock()
        pairing.discard(token)
        lock.unlock()
    }

    static func resetPendingStats() {
        lock.lock()
        pairing.reset()
        lock.unlock()
    }

    /// Captures and disarms the one-shot, or advances the sequence. Returns true when written.
    @discardableResult
    static func captureIfArmed(_ pb: CVPixelBuffer, token: UInt64 = 0) -> Bool {
        lock.lock()
        if armed {
            armed = false
            lock.unlock()
            discardPendingStats(token: token)
            let dir = TempArtifacts.newDumpDirectory()
            capture(pb, directory: dir, prefix: "d1", diagnostics: true)
            return true
        }
        guard let dir = sequenceDirectory, sequenceRemaining > 0 else {
            lock.unlock()
            discardPendingStats(token: token)
            return false
        }
        let index = sequenceIndex
        sequenceIndex += 1
        sequenceRemaining -= 1
        let stats = token != 0 ? pairing.take(token) : nil
        let finished = sequenceRemaining == 0
        if finished {
            sequenceDirectory = nil
        }
        lock.unlock()

        guard let frame = CopiedFrame(pb) else {
            discardPendingStats(token: token)
            return false
        }
        captureQueue.async {
            capture(frame, directory: dir, prefix: String(format: "frame-%03d", index))
            appendPacket(index: index, stats: stats, to: dir)
            if finished {
                print("dump: sequence complete; wrote \(index) frames to \(dir.path)")
            }
        }
        return true
    }

    private static func capture(_ pb: CVPixelBuffer, directory: URL, prefix: String,
                                diagnostics: Bool) {
        let format = CVPixelBufferGetPixelFormatType(pb)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let attachmentName = prefix == "d1" ? "d0-attachments.txt" : "\(prefix)-attachments.txt"
        var info = """
        pixel format: \(fourCC(format))
        dimensions: \(w)x\(h)
        planes: \(CVPixelBufferGetPlaneCount(pb))
        attachments:
        """
        if diagnostics {
            if let attachments = CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any] {
                for key in attachments.keys.sorted() {
                    info += "\n  \(key) = \(attachments[key]!)"
                }
            }
            if let attachments = CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any] {
                for key in attachments.keys.sorted() {
                    info += "\n  (not propagated) \(key) = \(attachments[key]!)"
                }
            }
        }

        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        guard CVPixelBufferIsPlanar(pb), CVPixelBufferGetPlaneCount(pb) >= 2 else {
            if diagnostics {
                try? info.write(to: directory.appendingPathComponent(attachmentName),
                                atomically: true, encoding: .utf8)
            }
            print("dump: wrote \(directory.path) (non-planar \(fourCC(format)); no Y/Cb/Cr planes)")
            return
        }

        let isTenBit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let maxCode = isTenBit ? 1023 : 255

        // Plane 0: luma.
        if let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            let pw = CVPixelBufferGetWidthOfPlane(pb, 0)
            let ph = CVPixelBufferGetHeightOfPlane(pb, 0)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            var minY = maxCode, maxY = 0
            var luma = [UInt16](repeating: 0, count: pw * ph)
            for y in 0..<ph {
                let row = (base + y * stride).assumingMemoryBound(to: UInt8.self)
                for x in 0..<pw {
                    let v: Int
                    if isTenBit {
                        let raw = row.withMemoryRebound(to: UInt16.self, capacity: pw) { $0[x] }
                        v = Int(FrameSample.tenBitCode(raw))
                    } else {
                        v = Int(row[x])
                    }
                    luma[y * pw + x] = UInt16(v)
                    minY = min(minY, v)
                    maxY = max(maxY, v)
                }
            }
            if diagnostics {
                info += "\nplane 0: \(pw)x\(ph) stride \(stride), Y min \(minY) max \(maxY)"
            }
            writePGM(directory.appendingPathComponent("\(prefix)-y.pgm"), pixels: luma,
                     width: pw, height: ph, maxValue: maxCode)
            if diagnostics {
                let boosted = luma.map { v -> UInt16 in
                    let d = Int(v) - (isTenBit ? 64 : 16)
                    return UInt16(max(0, min(maxCode, d * 8)))
                }
                writePGM(directory.appendingPathComponent("\(prefix)-y-boost.pgm"), pixels: boosted,
                         width: pw, height: ph, maxValue: maxCode)
                writeRows(directory.appendingPathComponent("\(prefix)-rows.csv"), luma: luma,
                          lumaWidth: pw, lumaHeight: ph, pb: pb, isTenBit: isTenBit)
            }
        }

        // Plane 1: interleaved Cb/Cr, written side by side.
        if let chromaBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
            let cw = CVPixelBufferGetWidthOfPlane(pb, 1)
            let ch = CVPixelBufferGetHeightOfPlane(pb, 1)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
            var pixels = [UInt16](repeating: 0, count: cw * 2 * ch)
            for y in 0..<ch {
                let row = chromaBase + y * stride
                for x in 0..<cw {
                    let vcb: Int
                    let vcr: Int
                    if isTenBit {
                        let p = row.assumingMemoryBound(to: UInt16.self)
                        vcb = Int(FrameSample.tenBitCode(p[x * 2]))
                        vcr = Int(FrameSample.tenBitCode(p[x * 2 + 1]))
                    } else {
                        let p = row.assumingMemoryBound(to: UInt8.self)
                        vcb = Int(p[x * 2])
                        vcr = Int(p[x * 2 + 1])
                    }
                    pixels[y * cw * 2 + x] = UInt16(vcb)
                    pixels[y * cw * 2 + cw + x] = UInt16(vcr)
                }
            }
            if diagnostics {
                info += "\nplane 1: \(cw)x\(ch) interleaved CbCr, stride \(stride)"
            }
            writePGM(directory.appendingPathComponent("\(prefix)-cbcr.pgm"), pixels: pixels,
                     width: cw * 2, height: ch, maxValue: maxCode)
        }

        if diagnostics {
            try? info.write(to: directory.appendingPathComponent(attachmentName),
                            atomically: true, encoding: .utf8)
        }
        print("dump: wrote \(directory.path) (\(prefix), \(fourCC(format)), \(w)x\(h))")
    }

    private static func capture(_ frame: CopiedFrame, directory: URL, prefix: String) {
        guard frame.planes.count >= 2 else { return }
        let maxCode = frame.isTenBit ? 1023 : 255
        let luma = frame.lumaPixels()
        writePGM(directory.appendingPathComponent("\(prefix)-y.pgm"), pixels: luma,
                 width: frame.planes[0].width, height: frame.planes[0].height,
                 maxValue: maxCode)

        let chroma = frame.chromaPixels()
        writePGM(directory.appendingPathComponent("\(prefix)-cbcr.pgm"), pixels: chroma,
                 width: frame.planes[1].width * 2, height: frame.planes[1].height,
                 maxValue: maxCode)
        print("dump: wrote \(directory.path) (\(prefix), copied planes)")
    }

    private static func appendPacket(index: Int, stats: FramePacketStats?, to directory: URL) {
        var record: [String: Any] = ["frameIndex": index]
        if let stats {
            record["receivedAt"] = stats.receivedAt
            record["bytes"] = stats.bytes
            record["nalTypes"] = stats.nalTypes.map(Int.init)
            record["isIRAP"] = stats.isIRAP
            record["isIDR"] = stats.isIDR
        }
        guard JSONSerialization.isValidJSONObject(record),
              let data = try? JSONSerialization.data(withJSONObject: record) else { return }
        var line = data
        line.append(0x0A)
        let url = directory.appendingPathComponent("packets.jsonl")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    private static func writePGM(_ url: URL, pixels: [UInt16], width: Int, height: Int,
                                 maxValue: Int) {
        var data = Data("P5\n\(width) \(height)\n\(maxValue)\n".utf8)
        if maxValue > 255 {
            for v in pixels {
                data.append(UInt8((v >> 8) & 0xFF))
                data.append(UInt8(v & 0xFF))
            }
        } else {
            for v in pixels { data.append(UInt8(min(255, v))) }
        }
        try? data.write(to: url)
    }

    private static func writeRows(_ url: URL, luma: [UInt16], lumaWidth: Int, lumaHeight: Int,
                                  pb: CVPixelBuffer, isTenBit: Bool) {
        var csv = "row,x,Y,Cb,Cr\n"
        let cw = CVPixelBufferGetWidthOfPlane(pb, 1)
        let ch = CVPixelBufferGetHeightOfPlane(pb, 1)
        guard let chroma = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        for fraction in [0.25, 0.5, 0.75] {
            let y = min(lumaHeight - 1, Int(Double(lumaHeight) * fraction))
            let cy = min(ch - 1, y / 2)
            let row = chroma + cy * stride
            for x in Swift.stride(from: 0, to: lumaWidth, by: 8) {
                let yv = luma[y * lumaWidth + x]
                let cx = min(cw - 1, x / 2)
                let vcb: Int
                let vcr: Int
                if isTenBit {
                    let p = row.assumingMemoryBound(to: UInt16.self)
                    vcb = Int(p[cx * 2])
                    vcr = Int(p[cx * 2 + 1])
                } else {
                    let p = row.assumingMemoryBound(to: UInt8.self)
                    vcb = Int(p[cx * 2])
                    vcr = Int(p[cx * 2 + 1])
                }
                csv += "\(y),\(x),\(yv),\(vcb),\(vcr)\n"
            }
        }
        try? csv.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func fourCC(_ code: OSType) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF),
                     UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return String(bytes: bytes, encoding: .ascii) ?? String(code)
    }
}

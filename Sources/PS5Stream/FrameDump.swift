// One-shot diagnostic dump of a decoded frame. Stage 0 of the colour investigation: it answers
// "does the decoded source already contain the banding?" before any renderer change.
//
// Writes into /tmp/ps5stream-dump-<timestamp>/:
//   d0-attachments.txt  every CVBuffer attachment + format, plane geometry and Y min/max
//   d1-y.pgm            full luma plane, as decoded
//   d1-y-boost.pgm      luma with the dark end stretched 8x, so 1-code steps are visible
//   d1-rows.csv         Y/Cb/Cr along the 25 %, 50 % and 75 % rows
//   d1-cbcr.pgm         Cb and Cr planes side by side

import CoreVideo
import Foundation

enum FrameDump {
    private static var armed = false
    private static let lock = NSLock()

    static func arm() {
        lock.lock()
        armed = true
        lock.unlock()
        print("dump: armed; the next decoded frame will be written to /tmp/ps5stream-dump-*")
    }

    /// Captures and disarms. Returns true when a dump was written.
    @discardableResult
    static func captureIfArmed(_ pb: CVPixelBuffer) -> Bool {
        lock.lock()
        let take = armed
        armed = false
        lock.unlock()
        guard take else { return false }
        capture(pb)
        return true
    }

    private static func capture(_ pb: CVPixelBuffer) {
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let dir = URL(fileURLWithPath: "/tmp/ps5stream-dump-\(stamp)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let format = CVPixelBufferGetPixelFormatType(pb)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        var info = """
        pixel format: \(fourCC(format))
        dimensions: \(w)x\(h)
        planes: \(CVPixelBufferGetPlaneCount(pb))
        attachments:
        """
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

        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        guard CVPixelBufferIsPlanar(pb), CVPixelBufferGetPlaneCount(pb) >= 2 else {
            try? info.write(to: dir.appendingPathComponent("d0-attachments.txt"),
                            atomically: true, encoding: .utf8)
            print("dump: wrote \(dir.path) (non-planar \(fourCC(format)); no Y/Cb/Cr planes)")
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
                        v = Int(row.withMemoryRebound(to: UInt16.self, capacity: pw) { $0[x] })
                    } else {
                        v = Int(row[x])
                    }
                    luma[y * pw + x] = UInt16(v)
                    minY = min(minY, v)
                    maxY = max(maxY, v)
                }
            }
            info += "\nplane 0: \(pw)x\(ph) stride \(stride), Y min \(minY) max \(maxY)"
            writePGM(dir.appendingPathComponent("d1-y.pgm"), pixels: luma, width: pw, height: ph,
                     maxValue: maxCode)
            // Stretch the darkest 32 codes of the video range so one-code steps become visible.
            let boosted = luma.map { v -> UInt16 in
                let d = Int(v) - (isTenBit ? 64 : 16)
                return UInt16(max(0, min(maxCode, d * 8)))
            }
            writePGM(dir.appendingPathComponent("d1-y-boost.pgm"), pixels: boosted,
                     width: pw, height: ph, maxValue: maxCode)
            writeRows(dir.appendingPathComponent("d1-rows.csv"), luma: luma, lumaWidth: pw,
                      lumaHeight: ph, pb: pb, isTenBit: isTenBit)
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
                        vcb = Int(p[x * 2])
                        vcr = Int(p[x * 2 + 1])
                    } else {
                        let p = row.assumingMemoryBound(to: UInt8.self)
                        vcb = Int(p[x * 2])
                        vcr = Int(p[x * 2 + 1])
                    }
                    pixels[y * cw * 2 + x] = UInt16(vcb)
                    pixels[y * cw * 2 + cw + x] = UInt16(vcr)
                }
            }
            info += "\nplane 1: \(cw)x\(ch) interleaved CbCr, stride \(stride)"
            writePGM(dir.appendingPathComponent("d1-cbcr.pgm"), pixels: pixels,
                     width: cw * 2, height: ch, maxValue: maxCode)
        }

        try? info.write(to: dir.appendingPathComponent("d0-attachments.txt"),
                        atomically: true, encoding: .utf8)
        print("dump: wrote \(dir.path) (pixel format \(fourCC(format)), \(w)x\(h))")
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

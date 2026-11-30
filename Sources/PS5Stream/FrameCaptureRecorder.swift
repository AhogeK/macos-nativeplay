import CoreVideo
import Foundation
import QuartzCore

/// Test-only capture of decoded frames, before colour conversion or tone mapping.
///
/// Each frame is written as a raw bi-planar `.yuv` file plus a `meta.json`. For 10-bit HDR the
/// samples stay in their native little-endian 16-bit storage; nothing is converted, so the
/// enhancement probe can compare the real PQ/Rec.2020 stream instead of a screen recording.
final class FrameCaptureRecorder {
    static let shared = FrameCaptureRecorder()

    private let lock = NSLock()
    private var directory: URL?
    private var limit = 0
    private var written = 0
    private var failed = false
    private var armed = false
    private var delay: TimeInterval = 0
    private var firstFrameAt: CFTimeInterval?
    private var onComplete: (() -> Void)?
    private var meta: [String: Any] = [:]
    private var status = ""
    private init() {}

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return directory != nil
    }

    func start(directory: URL, limit: Int, delay: TimeInterval = 0,
               onComplete: (() -> Void)? = nil) {
        guard limit > 0 else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        lock.lock()
        self.directory = directory
        self.limit = limit
        self.delay = max(0, delay)
        self.onComplete = onComplete
        armed = false
        firstFrameAt = nil
        written = 0
        failed = false
        meta = [:]
        status = self.delay > 0 ? "Capture: waiting \(Int(self.delay))s..." : "Capture: press R"
        lock.unlock()
        print("capture: will record \(limit) decoded frames after \(max(0, delay))s from first frame")
    }

    func trigger() {
        lock.lock()
        guard directory != nil, !armed, limit > 0, !failed else {
            lock.unlock()
            return
        }
        armed = true
        status = "Capture: recording..."
        lock.unlock()
        print("capture: trigger received")
    }

    var statusText: String {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    /// Called on the decoder thread. Copying a frame is synchronous, but the recorder lock is only
    /// held while choosing the frame index; all file I/O happens outside it.
    func capture(_ pixelBuffer: CVPixelBuffer) {
        var logMessage: String?
        lock.lock()
        guard let directory, limit > 0, written < limit, !failed else {
            lock.unlock()
            return
        }
        if !armed {
            if delay <= 0 {
                lock.unlock()
                return
            }
            let now = CACurrentMediaTime()
            if firstFrameAt == nil {
                firstFrameAt = now
                logMessage = "capture: first frame seen; waiting \(delay)s"
            }
            guard let firstFrameAt, now - firstFrameAt >= delay else {
                lock.unlock()
                if let logMessage { print(logMessage) }
                return
            }
            armed = true
            status = "Capture: recording..."
            logMessage = "capture: recording \(limit) frames now"
        }
        let index = written
        written += 1
        let shouldFinish = written == limit
        lock.unlock()
        if let logMessage { print(logMessage) }

        do {
            try write(pixelBuffer, index: index, to: directory)
        } catch {
            lock.lock()
            failed = true
            let path = directory.path
            lock.unlock()
            print("capture: failed at frame \(index): \(error); path \(path)")
            return
        }

        if shouldFinish {
            finish()
        }
    }

    private func write(_ pixelBuffer: CVPixelBuffer, index: Int, to directory: URL) throws {
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let bits = (pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                    pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange) ? 10 : 8
        let planes = CVPixelBufferGetPlaneCount(pixelBuffer)
        guard planes >= 2 else { throw CaptureError.unsupported("plane count \(planes)") }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        var data = Data()
        for plane in 0..<min(planes, 2) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane) else {
                throw CaptureError.unsupported("plane \(plane) has no base address")
            }
            let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for row in 0..<height {
                data.append(bytes.advanced(by: row * stride), count: stride)
            }
        }

        let url = directory.appendingPathComponent(String(format: "frame-%03d.yuv", index))
        try data.write(to: url, options: .atomic)

        if index == 0 {
            lock.lock()
            meta = [
                "width": CVPixelBufferGetWidth(pixelBuffer),
                "height": CVPixelBufferGetHeight(pixelBuffer),
                "pixelFormat": pixelFormat,
                "bitsPerComponent": bits,
                "planes": planes,
                "bytesPerRowY": CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0),
                "heightY": CVPixelBufferGetHeightOfPlane(pixelBuffer, 0),
                "bytesPerRowC": CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1),
                "heightC": CVPixelBufferGetHeightOfPlane(pixelBuffer, 1),
                "matrix": attachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey) ?? "unknown",
                "transfer": attachment(pixelBuffer, kCVImageBufferTransferFunctionKey) ?? "unknown",
                "primaries": attachment(pixelBuffer, kCVImageBufferColorPrimariesKey) ?? "unknown",
                "chromaLocation": attachment(pixelBuffer, kCVImageBufferChromaLocationTopFieldKey) ?? "unknown",
            ]
            lock.unlock()
        }
    }

    private func finish() {
        lock.lock()
        guard let directory else {
            lock.unlock()
            return
        }
        meta["frames"] = written
        meta["filePattern"] = "frame-%03d.yuv"
        let frames = written
        let metadata = meta
        let completion = onComplete
        status = "Capture: captured \(frames) frames"
        written = 0
        limit = 0
        armed = false
        firstFrameAt = nil
        onComplete = nil
        lock.unlock()

        do {
            let data = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: directory.appendingPathComponent("meta.json"), options: .atomic)
            print("capture: wrote \(metadata["frames"] ?? 0) frames to \(directory.path)")
        } catch {
            print("capture: metadata write failed: \(error)")
        }
        completion?()
    }

    private func attachment(_ pixelBuffer: CVPixelBuffer, _ key: CFString) -> String? {
        CVBufferCopyAttachment(pixelBuffer, key, nil) as? String
    }
}

private enum CaptureError: Error, CustomStringConvertible {
    case unsupported(String)
    var description: String {
        switch self {
        case .unsupported(let message): return message
        }
    }
}

// Compares each decoded picture with the previous one in the PS5's 60 fps stream.
//
// A 30 fps game is sent as repeated pictures inside that stream. Repeat detection is only used to
// choose which pictures form a source pair and to skip VT work in static scenes. It never decides
// whether frame generation is enabled: the user-selected mode is authoritative.
//
// Each frame is compared on a sparse grid (32,000 luma samples, a fraction of a millisecond on the
// CPU): a difference well below the recent level of motion means "repeat".

import CoreVideo
import FramePlanning

final class FrameCadence {
    private var previous: [UInt8] = []
    private var motion = 2.0          // typical difference between new pictures (8-bit code values)
    private(set) var stillScene = false
    private var repeatRun = 0
    private var uniqueThisSecond = 0, framesThisSecond = 0
    private var secondStart = CFAbsoluteTimeGetCurrent()
    /// New pictures per second over the last full second (informational only).
    private(set) var gameFPS = 0

    /// Start a new picture epoch: never mix comparison history across a stream pause or mode change.
    func reset() {
        previous.removeAll(keepingCapacity: true)
        motion = 2.0
        stillScene = false
        repeatRun = 0
        uniqueThisSecond = 0
        secondStart = CFAbsoluteTimeGetCurrent()
        gameFPS = 0
    }

    /// Clears the comparison reference after an FEC/IDR discontinuity without resetting the
    /// motion estimate, FPS counters, or generation mode. The recovered IDR frame becomes a
    /// clean baseline; the next duplicate can then be classified correctly.
    func resetReference() {
        previous.removeAll(keepingCapacity: true)
        repeatRun = 0
        stillScene = false
    }

    /// Returns whether `pb` repeats the frame before it.
    func observe(_ pb: CVPixelBuffer) -> Bool {
        let samples = sample(pb)
        defer { previous = samples }
        stillScene = false
        guard samples.count == previous.count, !samples.isEmpty else { return false }
        var sum = 0
        for i in 0..<samples.count { sum += abs(Int(samples[i]) - Int(previous[i])) }
        let diff = Double(sum) / Double(samples.count)

        // Below a fifth of recent motion (and under a code value) counts as a repeat.
        let isRepeat = diff < min(1.0, max(0.25, motion * 0.2))
        if isRepeat {
            repeatRun += 1
        } else {
            repeatRun = 0
            motion = motion * 0.9 + diff * 0.1
        }
        // A single repeated picture is normal for a 30 fps game in the 60 fps transport. Only a
        // sustained run is a static scene; using `motion` here made a 30 fps game's repeat frame
        // expire every VT pair before its result could arrive.
        stillScene = isRepeat && SceneClassification.isStill(repeatRun: repeatRun)

        framesThisSecond += 1
        if !isRepeat { uniqueThisSecond += 1 }
        let now = CFAbsoluteTimeGetCurrent()
        if now - secondStart >= 1 {
            gameFPS = Int((Double(uniqueThisSecond) / (now - secondStart)).rounded())
            uniqueThisSecond = 0; framesThisSecond = 0; secondStart = now
        }
        return isRepeat
    }

    /// Every 8th luma sample in both directions, as 8-bit values (works for 8- and 10-bit frames).
    private func sample(_ pb: CVPixelBuffer) -> [UInt8] {
        guard CVPixelBufferGetPlaneCount(pb) >= 1 else { return [] }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return [] }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let wide = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        var out = [UInt8]()
        out.reserveCapacity((w / 8) * (h / 8))
        for y in Swift.stride(from: 4, to: h, by: 8) {
            let row = base + y * stride
            for x in Swift.stride(from: 4, to: w, by: 8) {
                out.append(wide ? UInt8(row.load(fromByteOffset: x * 2, as: UInt16.self) >> 8) : row.load(fromByteOffset: x, as: UInt8.self))
            }
        }
        return out
    }
}

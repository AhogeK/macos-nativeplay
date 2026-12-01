import Foundation

/// Min/max of raw UInt16 code values sampled from a planar video buffer.
/// Used by the first-frame x420 diagnostic; keeps the sampling summary testable
/// independently of CoreVideo memory layouts.
public struct RawSampleRange: Equatable {
    public let min: UInt16
    public let max: UInt16

    public init(samples: [UInt16]) {
        guard let first = samples.first else {
            self.min = 0
            self.max = 0
            return
        }
        var lo = first
        var hi = first
        for sample in samples.dropFirst() {
            lo = Swift.min(lo, sample)
            hi = Swift.max(hi, sample)
        }
        self.min = lo
        self.max = hi
    }
}

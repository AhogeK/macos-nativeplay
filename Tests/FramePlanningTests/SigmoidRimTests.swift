import XCTest
import Foundation

/// Mirrors the SDR sigmoidize/unsigmoidize pair and 0.8 antiring clamp used by
/// the Clear EWA shader. This is a deterministic pixel-level regression for the
/// pure-black outline that appeared when the two transforms were reversed.
private enum SDRSigmoid {
    static let center = 0.75
    static let slope = 6.5
    static let offset = 1.0 / (1.0 + exp(slope * center))
    static let scale = 1.0 / (1.0 + exp(slope * (center - 1.0))) - offset

    static func sigmoidize(_ x: Double) -> Double {
        let q = min(max(x * scale + offset, 1e-6), 1 - 1e-6)
        return (log(q / (1 - q)) - log(offset / (1 - offset))) / slope
    }

    static func unsigmoidize(_ y: Double) -> Double {
        let bias = log(offset / (1 - offset))
        let raw = 1.0 / (1.0 + exp(-(min(max(y, 0), 1) * slope + bias)))
        return min(max((raw - offset) / scale, 0), 1)
    }
}

final class SigmoidRimTests: XCTestCase {
    func testEndpointsRoundTrip() {
        XCTAssertEqual(SDRSigmoid.sigmoidize(0), 0, accuracy: 1e-6)
        XCTAssertEqual(SDRSigmoid.sigmoidize(1), 1, accuracy: 1e-6)
        XCTAssertEqual(SDRSigmoid.unsigmoidize(SDRSigmoid.sigmoidize(0)), 0, accuracy: 1e-6)
        XCTAssertEqual(SDRSigmoid.unsigmoidize(SDRSigmoid.sigmoidize(1)), 1, accuracy: 1e-6)
    }

    func testNegativeLobeDoesNotCutBelowBackground() {
        let background = 0.04
        let backgroundInSigmoid = SDRSigmoid.sigmoidize(background)
        let undershoot = 0.02

        // 0.8 clamp toward the nearest 2x2 extrema leaves only 20% of the lobe.
        let clamped = backgroundInSigmoid + (undershoot * 0.2)
        let output = SDRSigmoid.unsigmoidize(backgroundInSigmoid - (clamped - backgroundInSigmoid))

        XCTAssertGreaterThan(output, background - 1.0 / 255.0)
        XCTAssertLessThan(output, background + 1.0 / 255.0)
    }
}

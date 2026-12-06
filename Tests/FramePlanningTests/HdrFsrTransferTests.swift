import XCTest
import FramePlanning

final class HdrFsrTransferTests: XCTestCase {
    func testPerceptualUsesProxyShoulderDirectlyOnPQ() {
        XCTAssertEqual(HdrFsrTransfer.perceptual(fromPQ: 0.5), 1.05 / 1.55, accuracy: 1e-9)
    }

    func testPerceptualMatchesFrameGenerationProxyTable() {
        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
        for code in [64, 256, 512, 940] {
            let pq = Double(code - 64) / 876.0
            let expected = (Double(table[code]) - 16.0) / 219.0
            XCTAssertEqual(HdrFsrTransfer.perceptual(fromPQ: pq), expected,
                           accuracy: 0.5 / 219.0)
        }
    }

    func testInverseRestoresPqCode() {
        let pq = 0.5
        let perceptual = HdrFsrTransfer.perceptual(fromPQ: pq)
        XCTAssertEqual(HdrFsrTransfer.pq(fromPerceptual: perceptual), pq, accuracy: 1e-9)
    }

    func testLimitedRangeEndpointsClamp() {
        XCTAssertEqual(HdrFsrTransfer.perceptual(fromPQ: 0.0), 0.0, accuracy: 1e-9)
        XCTAssertEqual(HdrFsrTransfer.perceptual(fromPQ: 1.0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(HdrFsrTransfer.pq(fromPerceptual: -0.1), 0.0, accuracy: 1e-9)
        XCTAssertEqual(HdrFsrTransfer.pq(fromPerceptual: 1.1), 1.0, accuracy: 1e-9)
    }
}

import XCTest
import simd
@testable import FramePlanning

final class ChromaClampTests: XCTestCase {
    func testBicubicChromaOvershootClampsToNeighborRange() {
        let out = ChromaClamp.clamp(
            SIMD2<Double>(0.92, 0.08),
            lo: SIMD2<Double>(0.40, 0.45),
            hi: SIMD2<Double>(0.60, 0.55)
        )
        XCTAssertEqual(out.x, 0.60, accuracy: 1e-9)
        XCTAssertEqual(out.y, 0.45, accuracy: 1e-9)
    }

    func testBicubicChromaInsideNeighborRangeIsUnchanged() {
        let value = SIMD2<Double>(0.48, 0.52)
        let out = ChromaClamp.clamp(
            value,
            lo: SIMD2<Double>(0.40, 0.45),
            hi: SIMD2<Double>(0.60, 0.55)
        )
        XCTAssertEqual(out.x, 0.48, accuracy: 1e-9)
        XCTAssertEqual(out.y, 0.52, accuracy: 1e-9)
    }
}

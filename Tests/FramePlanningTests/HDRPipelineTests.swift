import XCTest
import simd
@testable import FramePlanning

final class HDRPipelineTests: XCTestCase {
    func testPQ100NitReferenceMapsToEDROne() {
        let code = HDRColor.pqEncodeNormalized(nits: 100)
        XCTAssertEqual(HDRColor.edrLinear(fromPQ: code), 1.0, accuracy: 0.001)
    }

    func testPQDarkCodeStaysAboveFP16SubnormalRange() {
        let code = HDRColor.pqEncodeNormalized(nits: 0.61)
        let edr = HDRColor.edrLinear(fromPQ: code)
        XCTAssertGreaterThan(edr, 0.006)
        XCTAssertGreaterThan(edr, 6.103515625e-5)
    }

    func testPQPeakMapsToEDRHundredWithinFP16Range() {
        let edr = HDRColor.edrLinear(fromPQ: 1.0)
        XCTAssertEqual(edr, 100.0, accuracy: 0.001)
        XCTAssertLessThan(edr, 65504.0)
    }

    func testLiftShadowsKeepsPureBlackAtZero() {
        XCTAssertEqual(HDRColor.liftShadows(nits: 0, blackLiftNits: 0.45), 0, accuracy: 1e-12)
    }

    func testLiftShadowsRaisesNearBlackDetail() {
        let lifted = HDRColor.liftShadows(nits: 0.028, blackLiftNits: 0.45)
        XCTAssertGreaterThan(lifted, 0.10)
        XCTAssertLessThan(lifted, 0.11)
    }

    func testLiftShadowsIsIdentityAtTwentyNits() {
        XCTAssertEqual(HDRColor.liftShadows(nits: 20, blackLiftNits: 0.45), 20, accuracy: 1e-9)
    }


}

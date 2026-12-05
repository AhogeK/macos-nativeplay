import XCTest
@testable import FramePlanning

final class FramePairOrderTests: XCTestCase {
    func testLatePairDoesNotOvertakeMissingEarlierPair() {
        var order = FramePairOrder()
        order.enqueue(2, delivery: .realOnly)
        XCTAssertNil(order.nextReady(now: 10, targetAt: { _ in 5 }))

        order.enqueue(1, delivery: .realOnly)
        XCTAssertEqual(order.nextReady(now: 10, targetAt: { seq in seq == 1 ? 9 : 5 }), 1)

        XCTAssertEqual(order.emit(1), .realOnly)
        XCTAssertEqual(order.nextReady(now: 10, targetAt: { _ in 5 }), 2)
    }

    func testPairIsHeldUntilItsTargetTime() {
        var order = FramePairOrder()
        order.enqueue(1, delivery: .realOnly)
        XCTAssertNil(order.nextReady(now: 10, targetAt: { _ in 10.01 }))
        XCTAssertEqual(order.nextReady(now: 10.02, targetAt: { _ in 10.01 }), 1)
    }

    func testPairTargetIsTwoSourceIntervalsAfterSource() {
        XCTAssertEqual(
            FrameGenerationPlan.pairTargetTime(sourceTime: 100),
            100 + 2.0 / 60.0,
            accuracy: 1e-9)
    }

    func testSkippedBaselineSequenceDoesNotBlockLaterPairs() {
        var order = FramePairOrder()
        order.skip(1)
        order.enqueue(2, delivery: .realOnly)
        XCTAssertEqual(order.nextReady(now: 10, targetAt: { _ in 5 }), 2)
    }

    func testDuplicateRealOnlyCannotReplaceInterpolatedPair() {
        var order = FramePairOrder()
        order.enqueue(1, delivery: .interpolatedPair)
        order.enqueue(1, delivery: .realOnly)
        XCTAssertEqual(order.emit(1), .interpolatedPair)
    }
}

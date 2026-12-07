import XCTest
@testable import FramePlanning

final class TouchpadGestureTrackerTests: XCTestCase {
    func testStaticTouchWithoutClickDoesNotSendTouchDown() {
        var tracker = TouchpadGestureTracker()

        let first = tracker.update(primaryX: 0.5, primaryY: 0,
                                   secondaryX: 0, secondaryY: 0,
                                   physicalClickDown: false)
        let second = tracker.update(primaryX: 0.5, primaryY: 0,
                                    secondaryX: 0, secondaryY: 0,
                                    physicalClickDown: false)

        XCTAssertFalse(first.active.0)
        XCTAssertFalse(second.active.0)
    }

    func testSmallTouchMovementWithoutClickDoesNotSendTouchDown() {
        var tracker = TouchpadGestureTracker()

        _ = tracker.update(primaryX: 0.4, primaryY: 0,
                           secondaryX: 0, secondaryY: 0,
                           physicalClickDown: false)
        let moved = tracker.update(primaryX: 0.47, primaryY: 0,
                                   secondaryX: 0, secondaryY: 0,
                                   physicalClickDown: false)

        XCTAssertFalse(moved.active.0)
    }

    func testDeliberateSwipeWithoutClickSendsTouchDownAfterThreshold() {
        var tracker = TouchpadGestureTracker()

        _ = tracker.update(primaryX: 0.2, primaryY: 0,
                           secondaryX: 0, secondaryY: 0,
                           physicalClickDown: false)
        _ = tracker.update(primaryX: 0.3, primaryY: 0,
                           secondaryX: 0, secondaryY: 0,
                           physicalClickDown: false)
        let swiped = tracker.update(primaryX: 0.8, primaryY: 0,
                                    secondaryX: 0, secondaryY: 0,
                                    physicalClickDown: false)

        XCTAssertTrue(swiped.active.0)
        XCTAssertEqual(swiped.x.0, 1727)
        XCTAssertEqual(swiped.y.0, 539)
    }

    func testPhysicalClickSendsTouchDownImmediately() {
        var tracker = TouchpadGestureTracker()

        let clicked = tracker.update(primaryX: 0.5, primaryY: 0,
                                     secondaryX: 0, secondaryY: 0,
                                     physicalClickDown: true)

        XCTAssertTrue(clicked.active.0)
        XCTAssertEqual(clicked.x.0, 1439)
    }

    func testReleaseEndsSwipeAndNextTouchNeedsNewGesture() {
        var tracker = TouchpadGestureTracker()

        _ = tracker.update(primaryX: 0.2, primaryY: 0,
                           secondaryX: 0, secondaryY: 0,
                           physicalClickDown: false)
        _ = tracker.update(primaryX: 0.8, primaryY: 0,
                           secondaryX: 0, secondaryY: 0,
                           physicalClickDown: false)
        let released = tracker.update(primaryX: 0, primaryY: 0,
                                      secondaryX: 0, secondaryY: 0,
                                      physicalClickDown: false)
        let nextTouch = tracker.update(primaryX: 0.2, primaryY: 0,
                                       secondaryX: 0, secondaryY: 0,
                                       physicalClickDown: false)

        XCTAssertFalse(released.active.0)
        XCTAssertFalse(nextTouch.active.0)
    }
}

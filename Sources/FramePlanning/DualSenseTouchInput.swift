import Foundation

/// Converts normalized DualSense touchpad axes into Remote Play touch coordinates.
///
/// Touch contacts and the physical touchpad button are separate inputs. A bare finger contact
/// is deliberately not forwarded by `TouchpadGestureTracker`: on Remote Play some titles
/// interpret it as a touchpad click and open UI such as a map. A deliberate swipe is forwarded
/// after it moves far enough from the initial contact, so swipe-only gestures still reach the
/// console.
public struct DualSenseTouchInput {
    public let active: (Bool, Bool)
    public let x: (UInt16, UInt16)
    public let y: (UInt16, UInt16)

    public init(active: (Bool, Bool),
                primaryX: Float, primaryY: Float,
                secondaryX: Float, secondaryY: Float) {
        func point(_ x: Float, _ y: Float) -> (UInt16, UInt16) {
            (UInt16((x + 1) / 2 * 1919), UInt16((1 - y) / 2 * 1079))
        }

        let primary = point(primaryX, primaryY)
        let secondary = point(secondaryX, secondaryY)
        self.active = active
        x = (active.0 ? primary.0 : 0, active.1 ? secondary.0 : 0)
        y = (active.0 ? primary.1 : 0, active.1 ? secondary.1 : 0)
    }
}

/// Tracks whether a bare touch has become an intentional swipe.
///
/// A physical click sends the contact immediately. Without a click, the first sample only anchors
/// the finger; a contact is sent once the finger moves beyond `swipeDistance`. This keeps static
/// touches from opening click-only UI while preserving swipe-only game gestures.
public struct TouchpadGestureTracker {
    private static let swipeDistance: Float = 0.25

    private struct Finger {
        var anchored = false
        var anchorX: Float = 0
        var anchorY: Float = 0
        var sending = false
        mutating func reset() {
            anchored = false
            anchorX = 0
            anchorY = 0
            sending = false
        }

        mutating func update(x: Float, y: Float, clicked: Bool) -> Bool {
            guard x != 0 || y != 0 else {
                reset()
                return false
            }
            if clicked {
                anchored = true
                anchorX = x
                anchorY = y
                sending = true
                return true
            }
            guard anchored else {
                anchored = true
                anchorX = x
                anchorY = y
                return false
            }
            guard !sending else { return true }

            let dx = x - anchorX
            let dy = y - anchorY
            let threshold = TouchpadGestureTracker.swipeDistance
            guard dx * dx + dy * dy >= threshold * threshold else { return false }
            sending = true
            return true
        }
    }

    private var primary = Finger()
    private var secondary = Finger()

    public init() {}

    public mutating func update(primaryX: Float, primaryY: Float,
                                secondaryX: Float, secondaryY: Float,
                                physicalClickDown: Bool) -> DualSenseTouchInput {
        let primaryActive = primary.update(x: primaryX, y: primaryY, clicked: physicalClickDown)
        let secondaryActive = secondary.update(x: secondaryX, y: secondaryY, clicked: physicalClickDown)
        return DualSenseTouchInput(
            active: (primaryActive, secondaryActive),
            primaryX: primaryX,
            primaryY: primaryY,
            secondaryX: secondaryX,
            secondaryY: secondaryY)
    }
}

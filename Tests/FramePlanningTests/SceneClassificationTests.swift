import Testing
@testable import FramePlanning

struct SceneClassificationTests {
    @Test func oneRepeatedPictureIn30fpsStreamIsNotStatic() {
        // 30 fps game in a 60 fps transport: unique, repeat, unique, repeat ...
        #expect(!SceneClassification.isStill(repeatRun: 1))
    }

    @Test func twoRepeatedPicturesAreStillNotStatic() {
        // A short dropout or 15 fps source moment must not cancel every VT pair.
        #expect(!SceneClassification.isStill(repeatRun: 2))
    }

    @Test func sustainedRepeatRunIsStatic() {
        #expect(SceneClassification.isStill(repeatRun: 3))
        #expect(SceneClassification.isStill(repeatRun: 12))
    }
}

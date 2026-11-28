/// Scene classification for the 60 fps transport.
///
/// A 30 fps game inside the 60 fps stream produces exactly one repeated picture between unique
/// pictures, so `repeatRun == 1` is normal motion and must never be mistaken for a static scene.
/// A static scene needs a sustained run of repeats; motion alone is unreliable because slow
/// motion and compression noise both drive the sparse luma difference below 0.6.
public enum SceneClassification {
    /// A source picture is static after three consecutive repeats (50 ms at 60 fps).
    public static let stillRepeatRun = 3

    public static func isStill(repeatRun: Int) -> Bool {
        repeatRun >= stillRepeatRun
    }
}

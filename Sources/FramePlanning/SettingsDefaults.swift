import Foundation

public enum SettingsDefaults {
    public static let restorationMode: RestorationMode = .off
    public static let lowLatency = false
    public static let frameGeneration = false
    public static let streamMode: StreamMode = .vsync
    public static let viewportMode: ScalingMode = .fit
    public static let clampedCasStrength = 0.0
    public static let clampedCasLastStrength = 0.5
    public static let hudEnabled = true
    public static let hudOpacity = 0.35
    public static let audioVolume: Float = 1.0
    public static let vibration: Float = 0.2

    public static let productKeys: [String] = [
        "cleanup",
        "lowLatency",
        "restorationMode",
        "frameGeneration",
        "viewportMode",
        "hudEnabled",
        "hudOpacity",
        "audioVolume",
        "vibration",
        "clampedCasStrength",
        "clampedCasLastStrength",
    ]
}

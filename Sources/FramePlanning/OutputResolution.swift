import Foundation

public enum OutputResolution: String, CaseIterable {
    case native
    case p1440
    case p2160

    public var size: (width: Int, height: Int) {
        switch self {
        case .native: return (1920, 1080)
        case .p1440: return (2560, 1440)
        case .p2160: return (3840, 2160)
        }
    }

    public var label: String {
        switch self {
        case .native: return "Native"
        case .p1440: return "1440p"
        case .p2160: return "4K"
        }
    }
}

public enum SettingsDefaults {
    public static let restorationMode: RestorationMode = .off
    public static let lowLatency = false
    public static let frameGeneration = false
    public static let streamMode: StreamMode = .vsync
    public static let outputResolution: OutputResolution = .p2160
    public static let sharpness = 0.50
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
        "outputResolution",
        "upscaleSharpness",
        "hudEnabled",
        "hudOpacity",
        "audioVolume",
        "vibration",
        "clampedCasStrength",
        "clampedCasLastStrength",
    ]
}

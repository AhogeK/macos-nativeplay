import Foundation

/// Mutually exclusive presentation modes. The UI exposes one mode selector so the
/// saved preference can never be low latency and frame generation at the same time.
public enum StreamMode: String, CaseIterable, Equatable {
    case vsync
    case lowLatency
    case frameGeneration

    public init(lowLatency: Bool, frameGeneration: Bool) {
        if lowLatency {
            self = .lowLatency
        } else if frameGeneration {
            self = .frameGeneration
        } else {
            self = .vsync
        }
    }

    public var lowLatency: Bool { self == .lowLatency }
    public var frameGeneration: Bool { self == .frameGeneration }

    public var label: String {
        switch self {
        case .vsync: return "VSync 60"
        case .lowLatency: return "Low latency"
        case .frameGeneration: return "Frame generation 60→120"
        }
    }

    public var note: String {
        switch self {
        case .vsync: return "Default · 60 FPS, VSync"
        case .lowLatency: return "Direct present · may tear · no frame generation"
        case .frameGeneration: return "Fixed cadence · ~33 ms buffered latency"
        }
    }
}

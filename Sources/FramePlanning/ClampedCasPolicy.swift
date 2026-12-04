import Foundation

/// Discrete Native Classic CAS strengths exposed in settings.
public enum ClampedCasLevel: String, CaseIterable, Sendable {
    case off, low, medium, high

    public var strength: Double {
        switch self {
        case .off: return 0
        case .low: return 0.25
        case .medium: return 0.5
        case .high: return 1
        }
    }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    public init(strength: Double) {
        guard strength.isFinite else { self = .off; return }
        if strength < 0.125 { self = .off }
        else if strength < 0.375 { self = .low }
        else if strength < 0.75 { self = .medium }
        else { self = .high }
    }
}

/// Persisted current level and the last non-zero level used by the C shortcut.
public struct ClampedCasState: Equatable, Sendable {
    public private(set) var level: ClampedCasLevel
    public private(set) var lastNonZeroLevel: ClampedCasLevel

    public init(level: ClampedCasLevel = .off,
                lastNonZeroLevel: ClampedCasLevel = .medium) {
        self.level = level
        self.lastNonZeroLevel = lastNonZeroLevel == .off ? .medium : lastNonZeroLevel
    }

    public var storedStrength: Double { level.strength }
    public var effectiveStrength: Double { level.strength }

    public mutating func setLevel(_ newLevel: ClampedCasLevel) {
        level = newLevel
        if newLevel != .off { lastNonZeroLevel = newLevel }
    }

    public mutating func toggleLevel() {
        setLevel(level == .off ? lastNonZeroLevel : .off)
    }

    public mutating func reset() {
        self = Self()
    }

    public var note: String {
        level == .off
            ? "Native Classic SDR CAS Off · C enables \(lastNonZeroLevel.label)"
            : "Native Classic SDR CAS \(level.label) · C disables"
    }
}

/// Gate for the second 1080p pass. It consumes the *effective* restoration mode so a budget
/// lock cannot leave CAS running on an Off frame.
public enum ClampedCasPolicy {
    public static func isActive(effectiveMode: RestorationMode,
                                resolution: OutputResolution,
                                isTenBit: Bool,
                                state: ClampedCasState) -> Bool {
        effectiveMode == .classic
            && resolution == .native
            && !isTenBit
            && state.level != .off
    }
}

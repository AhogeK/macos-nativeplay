import Foundation

/// Persisted strength plus the transient `C`-key A/B bypass. The bypass never changes the
/// stored value: moving the slider or resetting settings clears it.
public struct ClampedCasState: Equatable, Sendable {
    public private(set) var storedStrength: Double
    public private(set) var temporaryBypass: Bool

    public init(storedStrength: Double = SettingsDefaults.clampedCasStrength,
                temporaryBypass: Bool = false) {
        self.storedStrength = min(max(storedStrength, 0), 1)
        self.temporaryBypass = temporaryBypass
    }

    public var effectiveStrength: Double { temporaryBypass ? 0 : storedStrength }

    public mutating func toggleBypass() {
        temporaryBypass.toggle()
    }

    public mutating func setStoredStrength(_ value: Double) {
        storedStrength = min(max(value, 0), 1)
        temporaryBypass = false
    }

    public mutating func reset() {
        self = Self()
    }

    public var note: String {
        let base = String(format: "Native Classic CAS %.2f · C toggles A/B", storedStrength)
        return temporaryBypass ? base + " · bypassed" : base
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
            && state.effectiveStrength > 0
    }
}

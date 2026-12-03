import Foundation

/// Product restoration modes. `legacyClear` is an offline comparison mode and is never
/// exposed by the public control.
public enum RestorationMode: String, CaseIterable, Sendable {
    case off
    case classic
    case neural
    case legacyClear

    /// Phase A exposes only Off and Classic.
    public static let publicCases: [RestorationMode] = [.off, .classic]

    /// Phase A exposes only Off and Classic; Neural is hidden until Phase B exists.
    public static let displayCases: [RestorationMode] = [.off, .classic]

    /// Shader contract: 0 off, 1 classic, 2 legacyClear. Neural is not wired and resolves off.
    public var shaderValue: UInt32 {
        switch self {
        case .off: return 0
        case .classic: return 1
        case .neural: return 0
        case .legacyClear: return 2
        }
    }

    /// Live contract: only Classic is eligible, SDR only, and a budget lock forces Off.
    public static func effective(_ requested: RestorationMode, isTenBit: Bool,
                                 budgetLocked: Bool) -> RestorationMode {
        guard !isTenBit, !budgetLocked, requested == .classic else { return .off }
        return .classic
    }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .classic: return "Classic"
        case .neural: return "Neural"
        case .legacyClear: return "Legacy clear"
        }
    }
}

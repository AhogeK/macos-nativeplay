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

    /// The control shows Neural as unavailable until Phase B exists.
    public static let displayCases: [RestorationMode] = [.off, .classic, .neural]

    public var label: String {
        switch self {
        case .off: return "Off"
        case .classic: return "Classic"
        case .neural: return "Neural"
        case .legacyClear: return "Legacy clear"
        }
    }
}

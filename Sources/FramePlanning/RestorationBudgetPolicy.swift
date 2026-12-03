import Foundation

/// Pure budget policy for the SDR restoration pass. The policy counts consecutive whole
/// `preRender` frames over budget; after `overBudgetLimit` it locks restoration off until an
/// explicit reset (user mode change or stream reconnect). It never recovers from the off state,
/// which is the oscillation trap.
public enum RestorationBudgetPolicy {
    public static let overBudgetLimit = 3

    public enum Status: Equatable, Sendable {
        case active
        case degradedLocked
    }

    public struct State: Equatable, Sendable {
        public var status: Status
        public var overBudgetStreak: Int

        public init(status: Status = .active, overBudgetStreak: Int = 0) {
            self.status = status
            self.overBudgetStreak = overBudgetStreak
        }
    }

    public static func observe(_ state: State, totalGpuMs: Double, budgetMs: Double) -> State {
        guard state.status == .active else { return state }
        guard totalGpuMs.isFinite, budgetMs.isFinite, budgetMs > 0 else { return state }
        guard totalGpuMs > budgetMs else {
            return State(status: .active, overBudgetStreak: 0)
        }
        let streak = state.overBudgetStreak + 1
        if streak >= overBudgetLimit {
            return State(status: .degradedLocked, overBudgetStreak: streak)
        }
        return State(status: .active, overBudgetStreak: streak)
    }

    public static func reset() -> State {
        State()
    }
}

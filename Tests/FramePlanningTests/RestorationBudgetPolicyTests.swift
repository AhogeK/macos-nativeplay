import XCTest
@testable import FramePlanning

final class RestorationBudgetPolicyTests: XCTestCase {
    func testTwoOverBudgetFramesKeepRunning() {
        var state = RestorationBudgetPolicy.State()
        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 18, budgetMs: 16.7)
        XCTAssertEqual(state.status, .active)
        XCTAssertEqual(state.overBudgetStreak, 2)
    }

    func testThirdConsecutiveOverBudgetFrameLocks() {
        var state = RestorationBudgetPolicy.State()
        for _ in 0..<3 {
            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
        }
        XCTAssertEqual(state.status, .degradedLocked)
    }

    func testGoodFrameResetsOverBudgetStreak() {
        var state = RestorationBudgetPolicy.State()
        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 10, budgetMs: 16.7)
        XCTAssertEqual(state.status, .active)
        XCTAssertEqual(state.overBudgetStreak, 0)

        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
        XCTAssertEqual(state.status, .active)
        XCTAssertEqual(state.overBudgetStreak, 2)
    }

    func testEqualBudgetIsNotOverBudget() {
        var state = RestorationBudgetPolicy.State()
        for _ in 0..<3 {
            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 16.7, budgetMs: 16.7)
        }
        XCTAssertEqual(state.status, .active)
        XCTAssertEqual(state.overBudgetStreak, 0)
    }

    func testLockedStateStaysLockedAfterHundredsOfGoodFrames() {
        var state = RestorationBudgetPolicy.State()
        for _ in 0..<3 {
            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
        }
        XCTAssertEqual(state.status, .degradedLocked)
        for _ in 0..<100 {
            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 1, budgetMs: 16.7)
        }
        XCTAssertEqual(state.status, .degradedLocked)
    }

    func testResetReturnsActiveState() {
        var state = RestorationBudgetPolicy.State()
        for _ in 0..<3 {
            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
        }
        XCTAssertEqual(state.status, .degradedLocked)
        state = RestorationBudgetPolicy.reset()
        XCTAssertEqual(state.status, .active)
        XCTAssertEqual(state.overBudgetStreak, 0)
    }
}

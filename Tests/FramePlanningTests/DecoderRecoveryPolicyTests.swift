import XCTest
@testable import FramePlanning

final class DecoderRecoveryPolicyTests: XCTestCase {
    func testDoesNotRebuildBeforeThreshold() {
        var policy = DecoderRecoveryPolicy(failureThreshold: 3, rebuildCooldown: 2)
        XCTAssertFalse(policy.recordFailure(now: 100))
        XCTAssertFalse(policy.recordFailure(now: 100.1))
    }

    func testRebuildsAtThreshold() {
        var policy = DecoderRecoveryPolicy(failureThreshold: 3, rebuildCooldown: 2)
        _ = policy.recordFailure(now: 100)
        _ = policy.recordFailure(now: 100.1)
        XCTAssertTrue(policy.recordFailure(now: 100.2))
    }

    func testSuccessResetsFailures() {
        var policy = DecoderRecoveryPolicy(failureThreshold: 3, rebuildCooldown: 2)
        _ = policy.recordFailure(now: 100)
        _ = policy.recordFailure(now: 100.1)
        policy.recordSuccess()
        XCTAssertFalse(policy.recordFailure(now: 100.2))
        XCTAssertFalse(policy.recordFailure(now: 100.3))
    }

    func testCooldownSuppressesRepeatedRebuilds() {
        var policy = DecoderRecoveryPolicy(failureThreshold: 2, rebuildCooldown: 2)
        _ = policy.recordFailure(now: 100)
        XCTAssertTrue(policy.recordFailure(now: 100.1))
        _ = policy.recordFailure(now: 100.2)
        XCTAssertFalse(policy.recordFailure(now: 100.3))
    }
    func testAwaitingKeyframeSkipsPictures() {
        var policy = DecoderRecoveryPolicy()
        policy.beginAwaitingKeyframe()
        XCTAssertFalse(policy.allowsFeed(hasIRAP: false))
        XCTAssertTrue(policy.allowsFeed(hasIRAP: true))
    }

    func testIRAPClearsGate() {
        var policy = DecoderRecoveryPolicy()
        policy.beginAwaitingKeyframe()
        policy.noteIRAP()
        XCTAssertTrue(policy.allowsFeed(hasIRAP: false))
    }
}

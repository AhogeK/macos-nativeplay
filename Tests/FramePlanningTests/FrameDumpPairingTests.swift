import XCTest
@testable import FramePlanning

final class FrameDumpPairingTests: XCTestCase {
    private func stats(_ bytes: Int) -> FramePacketStats {
        FramePacketStats(bytes: bytes, isIRAP: true, isIDR: false,
                         receivedAt: Double(bytes) / 100.0, nalTypes: [19])
    }

    func testDroppedTokenDoesNotOverwritePendingRecord() {
        var pairing = FramePacketPairing()
        let token = pairing.enqueue(stats(101))

        pairing.discard(token + 1)

        XCTAssertEqual(pairing.take(token)?.bytes, 101)
    }

    func testFailedDecodeDropsOnlyItsTokenWithoutShiftingLaterFrames() {
        var pairing = FramePacketPairing()
        let first = pairing.enqueue(stats(11))
        let failed = pairing.enqueue(stats(22))
        let third = pairing.enqueue(stats(33))

        pairing.discard(failed)

        XCTAssertEqual(pairing.take(first)?.bytes, 11)
        XCTAssertNil(pairing.take(failed))
        XCTAssertEqual(pairing.take(third)?.bytes, 33)
    }

    func testTwoFastDecodesKeepFIFOTokenOrder() {
        var pairing = FramePacketPairing()
        let first = pairing.enqueue(stats(1))
        let second = pairing.enqueue(stats(2))

        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 2)
        XCTAssertEqual(pairing.take(first)?.bytes, 1)
        XCTAssertEqual(pairing.take(second)?.bytes, 2)
    }

    func testCapturedFrameConsumesExactlyOneStatsRecord() {
        var pairing = FramePacketPairing()
        let token = pairing.enqueue(stats(77))

        XCTAssertEqual(pairing.take(token)?.bytes, 77)
        XCTAssertNil(pairing.take(token))
    }

    func testPendingTableIsBoundedToSixtyFourEntries() {
        var pairing = FramePacketPairing()
        var oldest: UInt64 = 0
        for bytes in 1...65 {
            let token = pairing.enqueue(stats(bytes))
            if bytes == 1 { oldest = token }
        }

        XCTAssertNil(pairing.take(oldest))
        XCTAssertEqual(pairing.take(2)?.bytes, 2)
    }

    func testResetClearsPendingButKeepsTokenMonotonic() {
        var pairing = FramePacketPairing()
        let stale = pairing.enqueue(stats(9))

        pairing.reset()
        let fresh = pairing.enqueue(stats(10))

        XCTAssertNil(pairing.take(stale))
        XCTAssertGreaterThan(fresh, stale)
        XCTAssertEqual(pairing.take(fresh)?.bytes, 10)
    }
}

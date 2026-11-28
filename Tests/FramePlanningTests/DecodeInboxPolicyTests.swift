import Foundation
import Testing
@testable import FramePlanning

struct DecodeInboxPolicyTests {
    private func annexB(_ type: UInt8, startCode: [UInt8] = [0, 0, 0, 1]) -> Data {
        Data(startCode + [type << 1, 0x01])
    }

    @Test func idrAndParameterSetsAreKeyframes() {
        // VPS, SPS, PPS, IDR_W_RADL, IDR_N_LP.
        for type: UInt8 in [32, 33, 34, 19, 20] {
            #expect(DecodeInboxPolicy.isKeyframe(annexB(type)), "NAL type \(type) must be a keyframe")
            #expect(DecodeInboxPolicy.isKeyframe(annexB(type, startCode: [0, 0, 1])),
                    "3-byte start code, NAL type \(type)")
        }
    }

    @Test func sliceTypesAreNotKeyframes() {
        for type: UInt8 in [0, 1, 2, 21, 22] {
            #expect(!DecodeInboxPolicy.isKeyframe(annexB(type)), "NAL type \(type) must not be a keyframe")
        }
    }

    @Test func garbageAndEmptyDataAreNotKeyframes() {
        #expect(!DecodeInboxPolicy.isKeyframe(Data()))
        #expect(!DecodeInboxPolicy.isKeyframe(Data([0, 0, 0, 0, 0])))
        #expect(!DecodeInboxPolicy.isKeyframe(Data(repeating: 0x55, count: 64)))
    }

    @Test func overflowDropsTheNewArrivalAndAsksForKeyframe() {
        let result = DecodeInboxPolicy.overflow(queued: 24, capacity: 24)
        #expect(result.dropped == 1)
        #expect(result.needsKeyframe)
        #expect(DecodeInboxPolicy.overflow(queued: 3, capacity: 24) == .init(dropped: 0, needsKeyframe: false))
    }
}

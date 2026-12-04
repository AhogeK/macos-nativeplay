import XCTest
@testable import FramePlanning

final class Phase0TraceTests: XCTestCase {
    func testPhase0TraceRingDropsOldestAndKeepsNewestOrder() {
        var ring = Phase0TraceRing<Int>(capacity: 2)
        XCTAssertEqual(ring.append(1), 0)
        XCTAssertEqual(ring.append(2), 0)
        XCTAssertEqual(ring.append(3), 1)
        XCTAssertEqual(ring.drain(), [2, 3])
        XCTAssertEqual(ring.drain(), [])
    }

    func testPhase0TraceRecordEncodesPhaseZeroFields() throws {
        let record = Phase0TraceRecord(
            token: 42,
            kind: .generated,
            mode: "vsync+fg",
            format: .sdr420v,
            receivedAt: 100.0,
            decodedAt: 100.002,
            enqueuedAt: 100.003,
            preRenderDequeuedAt: 100.004,
            presentTakenAt: 100.020,
            presentedAt: 100.030,
            pendingDepth: 7,
            readyDepth: 2,
            preRenderInFlight: 1,
            presentInFlight: 2,
            fiMs: 18.7,
            fiPreRenderInFlight: 1,
            fiRenderInFlight: 0,
            fiPresentInFlight: 2)
        let data = try JSONEncoder().encode([record])
        let decoded = try JSONDecoder().decode([Phase0TraceRecord].self, from: data)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].token, 42)
        XCTAssertEqual(decoded[0].kind, .generated)
        XCTAssertEqual(decoded[0].format, .sdr420v)
        XCTAssertEqual(decoded[0].fiMs, 18.7)
        XCTAssertEqual(decoded[0].pendingDepth, 7)
        XCTAssertEqual(decoded[0].fiPresentInFlight, 2)
    }

    func testPhase0PercentilesUseHandCheckedValues() {
        let values = (0...100).map(Double.init)
        let p = Phase0Percentiles(values)
        XCTAssertEqual(p.p10, 10, accuracy: 0.001)
        XCTAssertEqual(p.p50, 50, accuracy: 0.001)
        XCTAssertEqual(p.p95, 95, accuracy: 0.001)
        XCTAssertEqual(p.p99, 99, accuracy: 0.001)
    }

    func testFrameInterpolationTimingMarksContentionWhenAnyStageIsBusy() {
        let idle = FrameInterpolationTiming(ms: 12, format: .sdr420v,
                                            preRenderInFlight: 0, renderInFlight: 0,
                                            presentInFlight: 0)
        let busy = FrameInterpolationTiming(ms: 12, format: .hdrProxy,
                                            preRenderInFlight: 1, renderInFlight: 0,
                                            presentInFlight: 2)
        XCTAssertFalse(idle.gpuContended)
        XCTAssertTrue(busy.gpuContended)
        XCTAssertEqual(busy.format, .hdrProxy)
    }

    func testPhase0TraceWriterFlushesJSONLinesOnExplicitFlush() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("phase0-trace-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = Phase0TraceWriter(url: url)
        let record = Phase0TraceRecord(
            token: 7, kind: .real, mode: "low-latency", format: .sdr420v,
            receivedAt: 1, decodedAt: 2, enqueuedAt: 3, preRenderDequeuedAt: 4,
            presentTakenAt: 5, presentedAt: 6, pendingDepth: 1, readyDepth: 0,
            preRenderInFlight: 0, presentInFlight: 0, fiMs: 0,
            fiPreRenderInFlight: 0, fiRenderInFlight: 0, fiPresentInFlight: 0)
        writer.enqueue(record)
        writer.flush()
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 1)
        let decoded = try JSONDecoder().decode(Phase0TraceRecord.self,
                                               from: Data(text.utf8))
        XCTAssertEqual(decoded.token, 7)
    }
}

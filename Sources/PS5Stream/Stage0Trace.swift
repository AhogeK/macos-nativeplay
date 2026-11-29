import Foundation
import FramePlanning
import QuartzCore

/// One decoded frame's path through the client. The fields are written from the decoder,
/// render queue and presented handler, so each transition is protected by a lock.
final class FrameTrace {
    struct Snapshot {
        let receivedAt: CFTimeInterval
        let decodedAt: CFTimeInterval
        let enqueuedAt: CFTimeInterval
        let tickAt: CFTimeInterval
        let targetAt: CFTimeInterval
        let drawableRequestedAt: CFTimeInterval
        let drawableAt: CFTimeInterval
        let renderStartedAt: CFTimeInterval
        let committedAt: CFTimeInterval
        let gpuStart: CFTimeInterval
        let gpuEnd: CFTimeInterval
        let presentTakenAt: CFTimeInterval
        let presentCommittedAt: CFTimeInterval
        let presentedAt: CFTimeInterval
        let presentValid: Bool
    }

    let receivedAt: CFTimeInterval
    let decodedAt: CFTimeInterval
    private let lock = NSLock()
    private var presentValid = true
    private var enqueuedAt: CFTimeInterval = 0
    private var tickAt: CFTimeInterval = 0
    private var targetAt: CFTimeInterval = 0
    private var drawableRequestedAt: CFTimeInterval = 0
    private var drawableAt: CFTimeInterval = 0
    private var renderStartedAt: CFTimeInterval = 0
    private var committedAt: CFTimeInterval = 0
    private var presentTakenAt: CFTimeInterval = 0
    private var presentCommittedAt: CFTimeInterval = 0
    private var gpuStart: CFTimeInterval = 0
    private var gpuEnd: CFTimeInterval = 0
    private var presentedAt: CFTimeInterval = 0
    private var finished = false

    init(receivedAt: CFTimeInterval, decodedAt: CFTimeInterval) {
        self.receivedAt = receivedAt
        self.decodedAt = decodedAt
    }

    func markEnqueued(_ at: CFTimeInterval) {
        lock.lock(); enqueuedAt = at; lock.unlock()
    }
    func markTick(_ at: CFTimeInterval) {
        lock.lock(); tickAt = at; lock.unlock()
    }

    func markTarget(_ at: CFTimeInterval) {
        lock.lock(); targetAt = at; lock.unlock()
    }

    func markDrawableRequested(_ at: CFTimeInterval) {
        lock.lock(); drawableRequestedAt = at; lock.unlock()
    }

    func markDrawableAcquired(_ at: CFTimeInterval) {
        lock.lock(); drawableAt = at; lock.unlock()
    }

    func markRenderStarted(_ at: CFTimeInterval) {
        lock.lock(); renderStartedAt = at; lock.unlock()
    }

    func markCommitted(_ at: CFTimeInterval) {
        lock.lock(); committedAt = at; lock.unlock()
    }
    func markPresentTaken(_ at: CFTimeInterval) {
        lock.lock(); presentTakenAt = at; lock.unlock()
    }
    func markPresentCommitted(_ at: CFTimeInterval) {
        lock.lock(); presentCommittedAt = at; lock.unlock()
    }

    func markGPU(start: CFTimeInterval, end: CFTimeInterval) {
        lock.lock()
        gpuStart = start
        gpuEnd = end
        lock.unlock()
        finishIfReady()
    }

    func markPresented(_ at: CFTimeInterval, valid: Bool = true) {
        lock.lock()
        presentedAt = at
        presentValid = valid
        lock.unlock()
        finishIfReady()
    }

    private func finishIfReady() {
        lock.lock()
        guard !finished, gpuEnd > 0, presentedAt > 0 else {
            lock.unlock()
            return
        }
        finished = true
        let snapshot = Snapshot(
            receivedAt: receivedAt,
            decodedAt: decodedAt,
            enqueuedAt: enqueuedAt,
            tickAt: tickAt,
            targetAt: targetAt,
            drawableRequestedAt: drawableRequestedAt,
            drawableAt: drawableAt,
            renderStartedAt: renderStartedAt,
            committedAt: committedAt,
            gpuStart: gpuStart,
            gpuEnd: gpuEnd,
            presentTakenAt: presentTakenAt,
            presentCommittedAt: presentCommittedAt,
            presentedAt: presentedAt,
            presentValid: presentValid)
        lock.unlock()
        Stage0Trace.shared.record(snapshot)
    }
}

/// Stage 0 diagnostics. This only observes timestamps: it never changes frame selection,
/// pacing or rendering. A stall snapshot is written to /tmp when a gap crosses the threshold.
final class Stage0Trace {
    static let shared = Stage0Trace()

    private let lock = NSLock()
    private var events: [String] = []
    private var inputSendSamples: [Double] = []
    private var receiveToDecodeSamples: [Double] = []
    private var receiveGapSamples: [Double] = []
    private var callbackLagSamples: [Double] = []
    private var queueWaitSamples: [Double] = []
    private var drawableWaitSamples: [Double] = []
    private var wakeSamples: [Double] = []
    private var dispatchSamples: [Double] = []
    private var encodeSamples: [Double] = []
    private var gpuSamples: [Double] = []
    private var gpuToPresentSamples: [Double] = []
    private var commitToPresentSamples: [Double] = []
    private var readyWaitSamples: [Double] = []
    private var presentCommitToPresentSamples: [Double] = []
    private var preEncodeSamples: [Double] = []
    private var presentEncodeSamples: [Double] = []
    private var presentLeadSamples: [Double] = []
    private var totalSamples: [Double] = []
    private var lastReceivedAt: CFTimeInterval = 0
    private var lastDisplayLinkAt: CFTimeInterval = 0
    private var lastDumpAt: CFTimeInterval = 0
    private var presentFallbackCount = 0
    private var lastFallbackReported = 0

    private static let capacity = 240
    private let dumpQueue = DispatchQueue(label: "ps5stream.stage0.dump", qos: .utility)

    private init() {}

    func event(_ text: String) {
        lock.lock()
        events.append(String(format: "%.3f %@", CACurrentMediaTime(), text))
        if events.count > Self.capacity { events.removeFirst() }
        lock.unlock()
    }
    func presentFallback() {
        lock.lock(); presentFallbackCount += 1; lock.unlock()
    }

    func inputSend(_ ms: Double) {
        lock.lock()
        inputSendSamples.append(ms)
        if inputSendSamples.count > Self.capacity { inputSendSamples.removeFirst() }
        lock.unlock()
    }

    /// Network arrival gap, measured where the chiaki callback hands the access unit over.
    func received(_ at: CFTimeInterval) {
        guard at > 0 else { return }
        lock.lock()
        if lastReceivedAt > 0 {
            let gap = (at - lastReceivedAt) * 1000
            receiveGapSamples.append(gap)
            if receiveGapSamples.count > Self.capacity { receiveGapSamples.removeFirst() }
        }
        lastReceivedAt = at
        lock.unlock()
    }

    /// Display-link callback gap and lateness. `timestamp` is the vsync this callback belongs
    /// to; `at - timestamp` is how late the main run loop delivered it.
    func displayLinkTick(_ at: CFTimeInterval, timestamp: CFTimeInterval) {
        lock.lock()
        if timestamp > 0 {
            callbackLagSamples.append(max(0, (at - timestamp) * 1000))
            trim(&callbackLagSamples)
        }
        if lastDisplayLinkAt > 0 {
            let gap = (at - lastDisplayLinkAt) * 1000
            if gap > 16.7 {
                events.append(String(format: "%.3f display link gap %.1f ms", at, gap))
                if events.count > Self.capacity { events.removeFirst() }
            }
        }
        lastDisplayLinkAt = at
        lock.unlock()
    }

    func record(_ s: FrameTrace.Snapshot) {
        let timing = StagePhaseTiming(decodedAt: s.decodedAt,
                                      preRenderStartedAt: s.renderStartedAt,
                                      preRenderCommittedAt: s.committedAt,
                                      presentTakenAt: s.presentTakenAt,
                                      presentCommittedAt: s.presentCommittedAt,
                                      presentedAt: s.presentedAt)
        let receiveToDecode = max(0, (s.decodedAt - s.receivedAt) * 1000)
        let queueWait = timing.decToPre
        let drawableWait = s.drawableAt > 0 && s.drawableRequestedAt > 0
            ? max(0, (s.drawableAt - s.drawableRequestedAt) * 1000) : 0
        let wake = s.tickAt > 0 && s.drawableRequestedAt > 0
            ? max(0, (s.drawableRequestedAt - s.tickAt) * 1000) : 0
        let dispatch = s.tickAt > 0 && s.renderStartedAt > 0
            ? max(0, (s.renderStartedAt - s.tickAt) * 1000) : 0
        let encode = max(0, (s.committedAt - s.renderStartedAt) * 1000)
        let preEncode = timing.preRenderEncode ?? encode
        let presentEncode = timing.presentEncode ?? 0
        let gpu = max(0, (s.gpuEnd - s.gpuStart) * 1000)
        let gpuToPresent = max(0, (s.presentedAt - s.gpuEnd) * 1000)
        let commitToPresent = max(0, (s.presentedAt - s.committedAt) * 1000)
        // Signed: a negative value means the display link target was already in the past.
        let presentLead = s.targetAt > 0 ? (s.presentedAt - s.targetAt) * 1000 : 0
        let total = max(0, (s.presentedAt - s.decodedAt) * 1000)
        lock.lock()
        receiveToDecodeSamples.append(receiveToDecode)
        queueWaitSamples.append(queueWait)
        if let readyWait = timing.readyWait { readyWaitSamples.append(readyWait) }
        drawableWaitSamples.append(drawableWait)
        wakeSamples.append(wake)
        dispatchSamples.append(dispatch)
        encodeSamples.append(encode)
        if let value = timing.preRenderEncode { preEncodeSamples.append(value) }
        if let value = timing.presentEncode { presentEncodeSamples.append(value) }
        gpuSamples.append(gpu)
        if s.presentValid {
            gpuToPresentSamples.append(gpuToPresent)
            commitToPresentSamples.append(commitToPresent)
            if let presentCommit = timing.presentCommitToPresented {
                presentCommitToPresentSamples.append(presentCommit)
            }
            presentLeadSamples.append(presentLead)
            totalSamples.append(total)
        }
        trim(&receiveToDecodeSamples)
        trim(&queueWaitSamples)
        trim(&drawableWaitSamples)
        trim(&wakeSamples)
        trim(&readyWaitSamples)
        trim(&dispatchSamples)
        trim(&encodeSamples)
        trim(&preEncodeSamples)
        trim(&presentEncodeSamples)
        trim(&gpuSamples)
        if s.presentValid {
            trim(&gpuToPresentSamples)
            trim(&commitToPresentSamples)
            trim(&presentLeadSamples)
            trim(&presentCommitToPresentSamples)
            trim(&totalSamples)
        }
        lock.unlock()
    }

    private func trim(_ values: inout [Double]) {
        if values.count > Self.capacity { values.removeFirst() }
    }

    /// Called only on a real scheduling/network gap. The ring is copied before the file write,
    /// so the render queue is never blocked by disk I/O.
    func dumpIfStalled(_ reason: String) {
        let now = CACurrentMediaTime()
        lock.lock()
        guard now - lastDumpAt > 5 else {
            lock.unlock()
            return
        }
        lastDumpAt = now
        let copy = events
        lock.unlock()

        dumpQueue.async {
            let path = TempArtifacts.stallLogURL().path
            let header = "Stage 0 stall: \(reason)\n"
            let body = copy.joined(separator: "\n") + "\n"
            try? (header + body).write(toFile: path, atomically: true, encoding: .utf8)
            TempArtifacts.pruneStallLogs()
            print("stage0: dumped stall trace \(path)")
        }
    }

    /// Valid decode → presented percentiles for the HUD primary latency number.
    func latencyPair() -> (p50: Double, p95: Double) {
        lock.lock()
        let values = totalSamples
        lock.unlock()
        guard !values.isEmpty else { return (0, 0) }
        let sorted = values.sorted()
        return (sorted[sorted.count / 2],
                sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))])
    }
    func summary() -> String {
        lock.lock()
        let receive = percentilePair(receiveToDecodeSamples)
        let receiveGap = percentilePair(receiveGapSamples)
        let input = percentilePair(inputSendSamples)
        let queue = percentilePair(queueWaitSamples)
        let readyWait = percentilePair(readyWaitSamples)
        let drawable = percentilePair(drawableWaitSamples)
        let wake = percentilePair(wakeSamples)
        let dispatch = percentilePair(dispatchSamples)
        let callbackLag = percentilePair(callbackLagSamples)
        let encode = percentilePair(encodeSamples)
        let preEncode = percentilePair(preEncodeSamples)
        let presentEncode = percentilePair(presentEncodeSamples)
        let gpu = percentilePair(gpuSamples)
        let gpuPresent = percentilePair(gpuToPresentSamples)
        let commitPresent = percentilePair(commitToPresentSamples)
        let presentCommit = percentilePair(presentCommitToPresentSamples)
        let lead = percentilePair(presentLeadSamples)
        let total = percentilePair(totalSamples)
        let fallbackDelta = presentFallbackCount - lastFallbackReported
        lastFallbackReported = presentFallbackCount
        lock.unlock()
        return "stage0 recv \(receive) in-gap \(receiveGap) send \(input) dec→pre \(queue) ready_wait \(readyWait) "
            + "cb-lag \(callbackLag) wake \(wake) disp \(dispatch) draw \(drawable) pre_enc \(preEncode) pres_enc \(presentEncode) "
            + "gpu \(gpu) gpu→pres \(gpuPresent) c→pres \(commitPresent) pres_c→pres \(presentCommit) lead \(lead) total \(total) zero \(fallbackDelta) ms"
    }

    private func percentilePair(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "—" }
        let sorted = values.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        return String(format: "%.1f/%.1f", p50, p95)
    }
}

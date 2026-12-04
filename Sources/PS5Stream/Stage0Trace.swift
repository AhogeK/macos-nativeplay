import Foundation
import FramePlanning
import QuartzCore

/// One decoded frame's path through the client. Fields are written from decoder, render and
/// presentation callbacks, so transitions are protected by a lock.
final class FrameTrace {
    struct Snapshot {
        let token: UInt64
        let kind: Phase0TraceKind
        let format: Phase0TraceFormat
        let fi: FrameInterpolationTiming
        let receivedAt: CFTimeInterval
        let decodedAt: CFTimeInterval
        let enqueuedAt: CFTimeInterval
        let preRenderDequeuedAt: CFTimeInterval
        let pendingDepth: Int
        let readyDepth: Int
        let enqueuedPreRenderInFlight: Int
        let enqueuedPresentInFlight: Int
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

    let token: UInt64
    let kind: Phase0TraceKind
    let format: Phase0TraceFormat
    let receivedAt: CFTimeInterval
    let decodedAt: CFTimeInterval
    private let lock = NSLock()
    private var fi = FrameInterpolationTiming(ms: 0, format: .sdr420v,
                                              preRenderInFlight: 0, renderInFlight: 0,
                                              presentInFlight: 0)
    private var presentValid = true
    private var enqueuedAt: CFTimeInterval = 0
    private var preRenderDequeuedAt: CFTimeInterval = 0
    private var pendingDepth = 0
    private var readyDepth = 0
    private var enqueuedPreRenderInFlight = 0
    private var enqueuedPresentInFlight = 0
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

    init(token: UInt64 = 0, kind: Phase0TraceKind = .real,
         format: Phase0TraceFormat = .sdr420v,
         receivedAt: CFTimeInterval, decodedAt: CFTimeInterval) {
        self.token = token
        self.kind = kind
        self.format = format
        self.receivedAt = receivedAt
        self.decodedAt = decodedAt
    }

    func markInterpolation(_ timing: FrameInterpolationTiming) {
        lock.lock(); fi = timing; lock.unlock()
    }

    func markEnqueued(_ at: CFTimeInterval, pending: Int, ready: Int,
                      preRenderInFlight: Int, presentInFlight: Int) {
        lock.lock()
        enqueuedAt = at
        pendingDepth = pending
        readyDepth = ready
        enqueuedPreRenderInFlight = preRenderInFlight
        enqueuedPresentInFlight = presentInFlight
        lock.unlock()
    }

    func markPreRenderDequeued(_ at: CFTimeInterval) {
        lock.lock(); preRenderDequeuedAt = at; lock.unlock()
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
            token: token,
            kind: kind,
            format: format,
            fi: fi,
            receivedAt: receivedAt,
            decodedAt: decodedAt,
            enqueuedAt: enqueuedAt,
            preRenderDequeuedAt: preRenderDequeuedAt,
            pendingDepth: pendingDepth,
            readyDepth: readyDepth,
            enqueuedPreRenderInFlight: enqueuedPreRenderInFlight,
            enqueuedPresentInFlight: enqueuedPresentInFlight,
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
    private var inputEventToSendSamples: [Double] = []
    private var inputSendSamples: [Double] = []
    private var decodeInboxWaitSamples: [Double] = []
    private var vtDecodeSamples: [Double] = []
    private var fiPairEnqueueSamples: [Double] = []
    private var receiveToDecodeSamples: [Double] = []
    private var receiveGapSamples: [Double] = []
    private var callbackLagSamples: [Double] = []
    private var queueWaitSamples: [Double] = []
    private var lastFITiming = FrameInterpolationTiming(
        ms: 0, format: .sdr420v, preRenderInFlight: 0, renderInFlight: 0,
        presentInFlight: 0)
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

    private var fiTimings: [FrameInterpolationTiming] = []

    private var phase0Mode = "unknown"
    private var phase0Format: Phase0TraceFormat = .sdr420v
    private let phase0Writer: Phase0TraceWriter?
    private let phase0Queue = DispatchQueue(label: "ps5stream.stage0.jsonl", qos: .utility)
    private var phase0Timer: DispatchSourceTimer?

    private static let capacity = 240
    private let dumpQueue = DispatchQueue(label: "ps5stream.stage0.dump", qos: .utility)

    private init() {
        guard ProcessInfo.processInfo.environment["PS5STREAM_PHASE0_JSONL"] == "1" else {
            phase0Writer = nil
            return
        }
        let url = TempArtifacts.phase0TraceURL()
        phase0Writer = Phase0TraceWriter(url: url)
        print("stage0: phase0 JSONL \(url.path)")
        let timer = DispatchSource.makeTimerSource(queue: phase0Queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.phase0Writer?.flush() }
        timer.resume()
        phase0Timer = timer
    }

    deinit {
        phase0Timer?.cancel()
        phase0Writer?.flush()
    }

    func configure(mode: String, format: Phase0TraceFormat) {
        lock.lock()
        phase0Mode = mode
        phase0Format = format
        lock.unlock()
    }

    func event(_ text: String) {
        lock.lock()
        events.append(String(format: "%.3f %@", CACurrentMediaTime(), text))
        if events.count > Self.capacity { events.removeFirst() }
        lock.unlock()
    }
    func presentFallback() {
        lock.lock(); presentFallbackCount += 1; lock.unlock()
    }
    func fiTiming(_ timing: FrameInterpolationTiming) {
        lock.lock()
        fiTimings.append(timing)
        lastFITiming = timing
        if fiTimings.count > Self.capacity { fiTimings.removeFirst() }
        lock.unlock()
    }

    func latestFITiming() -> FrameInterpolationTiming {
        lock.lock()
        let value = lastFITiming
        lock.unlock()
        return value
    }
    func inputEventToSend(_ ms: Double) {
        lock.lock()
        inputEventToSendSamples.append(ms)
        if inputEventToSendSamples.count > Self.capacity { inputEventToSendSamples.removeFirst() }
        lock.unlock()
    }

    func inputSend(_ ms: Double) {
        lock.lock()
        inputSendSamples.append(ms)
        if inputSendSamples.count > Self.capacity { inputSendSamples.removeFirst() }
        lock.unlock()
    }

    func decodeInboxWait(_ ms: Double) {
        lock.lock()
        decodeInboxWaitSamples.append(ms)
        if decodeInboxWaitSamples.count > Self.capacity { decodeInboxWaitSamples.removeFirst() }
        lock.unlock()
    }

    func vtDecode(_ ms: Double) {
        lock.lock()
        vtDecodeSamples.append(ms)
        if vtDecodeSamples.count > Self.capacity { vtDecodeSamples.removeFirst() }
        lock.unlock()
    }

    func fiPairEnqueue(_ ms: Double) {
        lock.lock()
        fiPairEnqueueSamples.append(ms)
        if fiPairEnqueueSamples.count > Self.capacity { fiPairEnqueueSamples.removeFirst() }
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
        let mode = phase0Mode
        lock.unlock()

        guard let phase0Writer else { return }
        phase0Writer.enqueue(Phase0TraceRecord(
            token: s.token,
            kind: s.kind,
            mode: mode,
            format: s.format,
            presentValid: s.presentValid,
            receivedAt: s.receivedAt,
            decodedAt: s.decodedAt,
            enqueuedAt: s.enqueuedAt,
            preRenderDequeuedAt: s.preRenderDequeuedAt,
            tickAt: s.tickAt,
            targetAt: s.targetAt,
            drawableRequestedAt: s.drawableRequestedAt,
            drawableAt: s.drawableAt,
            renderStartedAt: s.renderStartedAt,
            committedAt: s.committedAt,
            presentTakenAt: s.presentTakenAt,
            presentCommittedAt: s.presentCommittedAt,
            gpuStart: s.gpuStart,
            gpuEnd: s.gpuEnd,
            presentedAt: s.presentedAt,
            pendingDepth: s.pendingDepth,
            readyDepth: s.readyDepth,
            preRenderInFlight: s.enqueuedPreRenderInFlight,
            presentInFlight: s.enqueuedPresentInFlight,
            fiMs: s.fi.ms,
            fiPreRenderInFlight: s.fi.preRenderInFlight,
            fiRenderInFlight: s.fi.renderInFlight,
            fiPresentInFlight: s.fi.presentInFlight))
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
        let inputEvent = percentilePair(inputEventToSendSamples)
        let input = percentilePair(inputSendSamples)
        let inbox = percentilePair(decodeInboxWaitSamples)
        let vt = percentilePair(vtDecodeSamples)
        let fiPair = percentilePair(fiPairEnqueueSamples)
        let fi = fiSummaryLocked()
        let queue = percentilePair(queueWaitSamples)
        let readyWait = percentilePair(readyWaitSamples)
        let drawable = percentilePair(drawableWaitSamples)
        let wake = percentilePair(wakeSamples)
        let dispatch = percentilePair(dispatchSamples)
        let callbackLag = percentilePair(callbackLagSamples)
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
        return "stage0 recv \(receive) in-gap \(receiveGap) hid→send \(inputEvent) send \(input) "
            + "inbox \(inbox) vt \(vt) fi \(fi) fi-pair \(fiPair) dec→pre \(queue) "
            + "ready_wait \(readyWait) cb-lag \(callbackLag) wake \(wake) disp \(dispatch) "
            + "draw \(drawable) pre_enc \(preEncode) pres_enc \(presentEncode) gpu \(gpu) "
            + "gpu→pres \(gpuPresent) c→pres \(commitPresent) pres_c→pres \(presentCommit) "
            + "lead \(lead) total \(total) zero \(fallbackDelta) ms"
    }

    private func fiSummaryLocked() -> String {
        guard !fiTimings.isEmpty else { return "—" }
        let p = Phase0Percentiles(fiTimings.map(\.ms))
        let sdr = fiTimings.filter { $0.format == .sdr420v }.count
        let hdr = fiTimings.count - sdr
        let contended = fiTimings.filter(\.gpuContended).count
        return String(format: "%.1f/%.1f sdr%d/hdr%d cont%d", p.p50, p.p95, sdr, hdr, contended)
    }

    private func percentilePair(_ values: [Double]) -> String {
        let p = Phase0Percentiles(values)
        guard !values.isEmpty else { return "—" }
        return String(format: "%.1f/%.1f", p.p50, p.p95)
    }
}

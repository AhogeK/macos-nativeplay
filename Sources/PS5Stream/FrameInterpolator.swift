// Frame generation for 30 fps games with Apple's machine-learning frame interpolation
// (VideoToolbox, macOS 26+). The 60 fps stream sends each game picture twice; FrameCadence
// drops the repeat and this module generates one full-resolution frame at phase 0.5.
// Native 60 fps games are shown untouched. There is no 120 fps generation: that mode was
// never able to hold its cadence and has been removed.
//
// The cost is one frame of latency: the real frame waits for the interpolation and is shown
// after its in-between.
//
// The low-latency interpolator only accepts 8-bit 4:2:0. HDR frames are 10-bit, so they're
// reduced to 8 bits with a little noise (dither) first; that turns would-be banding in the
// in-between frames into fine grain that averages out with the untouched 10-bit frames around it.

import CoreMedia
import CoreVideo
import Metal
import QuartzCore
import VideoToolbox
import FramePlanning

private let ditherSource = """
#include <metal_stdlib>
using namespace metal;
float noise(uint2 p, uint seed) {
    uint h = p.x * 1973u + p.y * 9277u + seed * 26699u;
    h = (h ^ (h >> 13)) * 1274126177u;
    return float(h & 0xffffu) / 65535.0 - 0.5;
}
// 10-bit (MSB-aligned in 16) -> 8-bit, one plane; video-range codes map exactly by dividing by 4.
kernel void dither(texture2d<float, access::read> src [[texture(0)]],
                   texture2d<float, access::write> dst [[texture(1)]],
                   constant uint &seed [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 v = src.read(gid) * 255.0;
    float4 n = float4(noise(gid, seed), noise(gid, seed + 7u), 0, 0);
    dst.write(clamp(floor(v + 0.5 + n), 0.0, 255.0) / 255.0, gid);
}
"""

/// Frame generation target. `off` follows the 1080p60 stream natively; `fps120` generates one
/// in-between for every non-static transport frame. No game-internal frame-rate detection is used.
enum InterpolationMode: String, CaseIterable {
    case off
    case fps120 = "60"

    var displayName: String {
        switch self {
        case .off: return "Native"
        case .fps120: return "60→120 generated"
        }
    }

    var next: InterpolationMode {
        switch self {
        case .off: return .fps120
        case .fps120: return .off
        }
    }
}

private final class PendingPair {
    let id: UInt64
    let epoch: UInt64
    let real: CVPixelBuffer
    let started: CFTimeInterval
    let emit: (CVPixelBuffer, Bool) -> Void
    /// VTFrameProcessorFrame/parameters and every source/destination buffer stay alive until the
    /// completion callback has run, even after the presentation deadline has discarded the result.
    let hold: [Any]

    init(id: UInt64, epoch: UInt64, real: CVPixelBuffer, started: CFTimeInterval,
         emit: @escaping (CVPixelBuffer, Bool) -> Void, hold: [Any]) {
        self.id = id
        self.epoch = epoch
        self.real = real
        self.started = started
        self.emit = emit
        self.hold = hold
    }
}

struct GenerationTelemetry {
    let uniqueIn: Int
    let repeatDrop: Int
    let stillPass: Int
    let creditSkip: Int
    let genOK: Int
    let hold: Int
    let skipExpiredUnique: Int
    let skipExpiredStill: Int
    let skipBusy: Int
    let skipDeadline: Int
    let skipCooldown: Int
    let skipFailure: Int
    let skipRecovery: Int
    let skipSetup: Int
    let skipTotal: Int

    var line: String {
        String(format: "uniq_in=%d rep_drop=%d still=%d phase_skip=%d gen_ok=%d hold=%d sk_exp_uniq=%d sk_exp_still=%d sk_busy=%d sk_dead=%d sk_cool=%d sk_fail=%d sk_rec=%d sk_setup=%d sk_total=%d",
               uniqueIn, repeatDrop, stillPass, creditSkip, genOK, hold,
               skipExpiredUnique, skipExpiredStill, skipBusy, skipDeadline,
               skipCooldown, skipFailure, skipRecovery, skipSetup, skipTotal)
    }
}

private struct GenerationCounts {
    var uniqueIn = 0
    var repeatDrop = 0
    var stillPass = 0
    var creditSkip = 0
    var genOK = 0
    var hold = 0
    var skipExpiredUnique = 0
    var skipExpiredStill = 0
    var skipBusy = 0
    var skipDeadline = 0
    var skipCooldown = 0
    var skipFailure = 0
    var skipRecovery = 0
    var skipSetup = 0
    var skipTotal = 0

    static func - (lhs: GenerationCounts, rhs: GenerationCounts) -> GenerationCounts {
        var d = GenerationCounts()
        d.uniqueIn = lhs.uniqueIn - rhs.uniqueIn
        d.repeatDrop = lhs.repeatDrop - rhs.repeatDrop
        d.stillPass = lhs.stillPass - rhs.stillPass
        d.creditSkip = lhs.creditSkip - rhs.creditSkip
        d.genOK = lhs.genOK - rhs.genOK
        d.hold = lhs.hold - rhs.hold
        d.skipExpiredUnique = lhs.skipExpiredUnique - rhs.skipExpiredUnique
        d.skipExpiredStill = lhs.skipExpiredStill - rhs.skipExpiredStill
        d.skipBusy = lhs.skipBusy - rhs.skipBusy
        d.skipDeadline = lhs.skipDeadline - rhs.skipDeadline
        d.skipCooldown = lhs.skipCooldown - rhs.skipCooldown
        d.skipFailure = lhs.skipFailure - rhs.skipFailure
        d.skipRecovery = lhs.skipRecovery - rhs.skipRecovery
        d.skipSetup = lhs.skipSetup - rhs.skipSetup
        d.skipTotal = lhs.skipTotal - rhs.skipTotal
        return d
    }
}

final class FrameInterpolator {
    private let workQueue = DispatchQueue(label: "interpolator.work", qos: .userInteractive)
    private let vtQueue = DispatchQueue(label: "interpolator.vt", qos: .userInteractive)
    private let deadlineQueue = DispatchQueue(label: "interpolator.deadline", qos: .userInteractive, attributes: .concurrent)

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let dither: MTLComputePipelineState
    private var textureCache: CVMetalTextureCache!

    private var session: AnyObject?  // VTFrameProcessor (macOS 26+)
    private var size = (0, 0)
    private var sessionStarting = false
    private var sessionRequestID: UInt64 = 0

    private var inputPool: CVPixelBufferPool?
    private var outputPool: CVPixelBufferPool?
    private var previous: CVPixelBuffer?  // last real frame, 8-bit, as fed to the interpolator
    private var previousPTS: CMTime?
    private var nextPTS: Int64 = 0
    private var failed = false
    private var retryAfter: CFTimeInterval = 0

    private let counters = NSLock()
    private var planner = FrameGenerationPlan()
    private var pairScheduler = FramePairScheduler()
    private var epoch: UInt64 = 0
    private var recoveryEpoch: UInt64 = 0
    private var recoveryPriming = false
    private var pairID: UInt64 = 0
    private var inFlightPair: PendingPair?
    private var cooldown = GenerationCooldown()
    private var lastArrivalAt: CFTimeInterval = 0

    private var _inFlight = 0
    private var _vtExecMs = 0.0
    private var _vtExecSamples: [Double] = []
    private var _generated = 0
    private var _droppedRepeats = 0
    private var _skipped = 0
    private var _vtLateCount = 0
    private var _deadlineMs = 0.0
    private var _hardFailures = 0
    private var _cooldownUntil: CFTimeInterval = 0
    private var counts = GenerationCounts()
    private var lastCounts = GenerationCounts()

    var vtExecMs: Double { counters.lock(); defer { counters.unlock() }; return _vtExecMs }
    var lastMs: Double { vtExecMs }
    var generated: Int { counters.lock(); defer { counters.unlock() }; return _generated }
    var droppedRepeats: Int { counters.lock(); defer { counters.unlock() }; return _droppedRepeats }
    var skipped: Int { counters.lock(); defer { counters.unlock() }; return _skipped }
    var vtLateCount: Int { counters.lock(); defer { counters.unlock() }; return _vtLateCount }
    var lateDrops: Int { vtLateCount }
    var deadlineMs: Double { counters.lock(); defer { counters.unlock() }; return _deadlineMs }
    var hardFailures: Int { counters.lock(); defer { counters.unlock() }; return _hardFailures }
    var inCooldown: Bool { counters.lock(); defer { counters.unlock() }; return _cooldownUntil > CACurrentMediaTime() }
    var telemetry: String {
        counters.lock()
        defer { counters.unlock() }
        return String(format: "cool=%@ late=%d hard=%d",
                      _cooldownUntil > CACurrentMediaTime() ? "yes" : "no",
                      _vtLateCount, _hardFailures)
    }

    func takeGenerationTelemetry() -> GenerationTelemetry {
        counters.lock()
        defer { counters.unlock() }
        let d = counts - lastCounts
        lastCounts = counts
        return GenerationTelemetry(
            uniqueIn: d.uniqueIn, repeatDrop: d.repeatDrop, stillPass: d.stillPass,
            creditSkip: d.creditSkip, genOK: d.genOK, hold: d.hold,
            skipExpiredUnique: d.skipExpiredUnique, skipExpiredStill: d.skipExpiredStill,
            skipBusy: d.skipBusy, skipDeadline: d.skipDeadline, skipCooldown: d.skipCooldown,
            skipFailure: d.skipFailure, skipRecovery: d.skipRecovery, skipSetup: d.skipSetup,
            skipTotal: d.skipTotal)
    }
    /// Never calls back into the work queue: stats and the emission queue read this while the
    /// work queue may be busy, so a synchronous dispatch here can stall presentation.
    var inFlightCount: Int { counters.lock(); defer { counters.unlock() }; return _inFlight }

    /// VT execution percentiles from completed callbacks only. Deadline misses are counted by
    /// `vtLateCount`, and the latest timeout is exposed separately by `deadlineMs`.
    var latencyStats: String {
        counters.lock()
        let samples = _vtExecSamples
        counters.unlock()
        guard !samples.isEmpty else { return "—" }
        let sorted = samples.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let p99 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))]
        return String(format: "%.1f/%.1f/%.1f", p50, p95, p99)
    }

    private func noteVTExecution(_ ms: Double) {
        counters.lock()
        _vtExecMs = ms
        if _vtExecSamples.count >= 240 { _vtExecSamples.removeFirst() }
        _vtExecSamples.append(ms)
        counters.unlock()
    }

    private func noteDeadline(_ ms: Double) {
        counters.lock()
        _deadlineMs = ms
        _vtLateCount += 1
        counters.unlock()
    }

    private func bumpVTLate() {
        counters.lock()
        _vtLateCount += 1
        counters.unlock()
    }

    private func bumpSkipped() { counters.lock(); _skipped += 1; counts.skipTotal += 1; counters.unlock() }
    private func bumpCount(_ key: WritableKeyPath<GenerationCounts, Int>) {
        counters.lock(); counts[keyPath: key] += 1; counters.unlock()
    }

    /// Mirrors cooldown state for telemetry without dispatching back onto `workQueue`.
    private func noteCooldownState() {
        counters.lock()
        _cooldownUntil = cooldown.until
        counters.unlock()
    }


    static var isSupported: Bool {
        if #available(macOS 26.0, *) { return VTLowLatencyFrameInterpolationConfiguration.isSupported }
        return false
    }

    init?(device: MTLDevice) {
        guard Self.isSupported, let cq = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: ditherSource, options: nil),
              let fn = lib.makeFunction(name: "dither"),
              let p = try? device.makeComputePipelineState(function: fn) else { return nil }
        self.device = device
        commandQueue = cq
        dither = p
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
    }

    /// Takes each decoded frame. One real frame may wait for a VT result in the single-pair
    /// slot, and one further unique picture parks in the one-slot mailbox; a deadline, a newer
    /// source frame, or pair completion releases both. No token queue exists, so no missing
    /// token can ever block presentation.
    func push(_ frame: CVPixelBuffer, repeatFrame: Bool = false, stillScene: Bool = false,
              mode: InterpolationMode = .fps120, generate: Bool = true,
              emit: @escaping (CVPixelBuffer, Bool) -> Void) {
        workQueue.async { [self] in
            let now = CACurrentMediaTime()
            if failed && now >= retryAfter { failed = false }
            let interval = lastArrivalAt > 0 ? now - lastArrivalAt : 1.0 / 60.0
            lastArrivalAt = now
            cooldown.observeArrival(now, interval: interval)
            noteCooldownState()

            let wantsEndpoints = mode != .off

            // A still picture releases every held frame first: stale generated work cannot
            // reorder real frames. The planner may then duplicate the real picture to fill the
            // second display beat without invoking VT on identical images.
            if stillScene {
                if let pair = inFlightPair, pairScheduler.expire(pair.id) == .releaseReal {
                    pair.emit(pair.real, false)
                    bumpSkipped()
                    bumpCount(\.skipExpiredStill)
                }
                flushMailbox(endpoints: wantsEndpoints)
            }

            // One real frame primes a fresh endpoint pair after a discontinuity. Repeated notices
            // for the same outage are coalesced before this point, so only one frame is consumed.
            if recoveryPriming {
                recoveryPriming = false
                bumpSkipped()
                bumpCount(\.skipRecovery)
                if wantsEndpoints { remember(frame) }
                emit(frame, false)
                return
            }
            // Defensive: if the pair cleared between callbacks, hand any parked frame over
            // before deciding this frame's placement, so source order can never invert.
            if inFlightPair == nil && mailbox != nil { promoteMailboxIfIdle() }

            // Model readiness is independent of pair activity: a held frame keeps its generation
            // intent for promotion, so an in-flight pair can no longer starve the planner.
            let modelReady = generate && !failed && cooldown.allowsGeneration(at: now)
            let decision = planner.decide(
                repeatFrame: repeatFrame, stillScene: stillScene,
                mode: mode == .off ? .off : .fps120,
                // `generate` means the mode is on and the display has a second beat. VT health is
                // applied by FramePlacement; a still duplicate never needs VT and must not be
                // disabled by a soft model cooldown.
                canGenerate: generate)
            if planner.lastCreditSkip { bumpCount(\.creditSkip) }
            bumpDecisionCount(decision, repeatFrame: repeatFrame, stillScene: stillScene)

            let placement = placeFrame(pairActive: inFlightPair != nil,
                                       waitingFull: mailbox != nil,
                                       decision: decision,
                                       modelReady: modelReady)
            switch placement {
            case .drop:
                bumpDropped()
                // Encoded copies of a still picture refresh the endpoint even when dropped.
                if wantsEndpoints && stillScene { remember(frame) }

            case .passThrough:
                if wantsEndpoints { remember(frame) }
                if wantsEndpoints, generate, !modelReady {
                    bumpNotReadySkip(failed: failed, inFlight: false,
                                     cooling: !cooldown.allowsGeneration(at: now))
                }
                emit(frame, false)
                if decision == .duplicate { emit(frame, false) }

            case .startGeneration:
                if #available(macOS 26.0, *) {
                    startGeneration(frame, emit: emit)
                } else {
                    if wantsEndpoints { remember(frame) }
                    bumpSkipped()
                    bumpCount(\.skipSetup)
                    emit(frame, false)
                }

            case .holdInSlot:
                holdInMailbox(frame, decision: decision, endpoints: wantsEndpoints, emit: emit)

            case .expirePairHoldNewest:
                // More than a full source frame behind: release the active real frame, then the
                // old mailbox real frame, then park only the newest picture. This preserves
                // source order; the newest frame never silently overwrites a real frame.
                if let pair = inFlightPair, pairScheduler.expire(pair.id) == .releaseReal {
                    pair.emit(pair.real, false)
                    bumpSkipped()
                    bumpCount(\.skipExpiredUnique)
                    if pair.epoch == epoch { bumpVTLate() }
                }
                flushMailbox(endpoints: wantsEndpoints)
                holdInMailbox(frame, decision: decision, endpoints: wantsEndpoints, emit: emit)
            }
        }
    }

    private func decisionIsGenerated(_ decision: FrameGenerationPlan.Decision) -> Bool {
        if case .generated = decision { return true }
        return false
    }

    /// One parked source frame waiting for the active VT pair to clear (mechanism A). It keeps
    /// its generation intent, so promotion starts VT immediately instead of skipping.
    private struct MailboxEntry {
        let id: UInt64
        let frame: CVPixelBuffer
        let wantsGeneration: Bool
        let endpoints: Bool
        let emit: (CVPixelBuffer, Bool) -> Void
    }

    private var mailbox: MailboxEntry?
    private var mailboxID: UInt64 = 0

    private func holdInMailbox(_ frame: CVPixelBuffer, decision: FrameGenerationPlan.Decision,
                               endpoints: Bool,
                               emit: @escaping (CVPixelBuffer, Bool) -> Void) {
        mailboxID &+= 1
        let entry = MailboxEntry(id: mailboxID, frame: frame,
                                 wantsGeneration: decisionIsGenerated(decision),
                                 endpoints: endpoints, emit: emit)
        mailbox = entry
        bumpCount(\.hold)
        // Pass-through safety net: a pair that never returns must not park a real frame past
        deadlineQueue.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
            guard let self else { return }
            self.workQueue.async { self.flushMailboxIfStillHeld(entry.id, endpoints: endpoints) }
        }
    }

    private func flushMailboxIfStillHeld(_ id: UInt64, endpoints: Bool) {
        guard let entry = mailbox, entry.id == id else { return }
        mailbox = nil
        emitMailboxReal(entry, endpoints: endpoints)
    }

    /// Releases every parked frame as a real frame (static scene, discontinuity, reset).
    private func flushMailbox(endpoints: Bool) {
        guard let entry = mailbox else { return }
        mailbox = nil
        emitMailboxReal(entry, endpoints: endpoints)
    }

    private func emitMailboxReal(_ entry: MailboxEntry, endpoints: Bool) {
        if endpoints { remember(entry.frame) }
        entry.emit(entry.frame, false)
    }

    /// Pair cleared (callback, lost timer, or reset): hand the parked frame over — start its
    /// generation when the model is usable, otherwise emit it as real. Never drops a frame.
    private func promoteMailboxIfIdle() {
        guard inFlightPair == nil, let entry = mailbox else { return }
        mailbox = nil
        let ready = !failed && cooldown.allowsGeneration(at: CACurrentMediaTime())
        if entry.wantsGeneration, ready, entry.endpoints, #available(macOS 26.0, *) {
            startGeneration(entry.frame, emit: entry.emit)
        } else {
            emitMailboxReal(entry, endpoints: entry.endpoints)
        }
    }


    /// Clears only interpolation history after a decoder discontinuity. Repeated FEC/decode/source-gap
    /// notices for the same outage are coalesced: one recovery prime per discontinuity epoch.
    /// The VT session stays intact; an in-flight result is invalidated once.
    func noteDiscontinuity(_ reason: String) {
        workQueue.async { [self] in
            guard !recoveryPriming else {
                print("interpolation: discontinuity (\(reason)); coalesced with recovery epoch \(recoveryEpoch)")
                return
            }
            recoveryPriming = true
            recoveryEpoch &+= 1
            if let pair = inFlightPair, pairScheduler.invalidate() == .releaseReal {
                pair.emit(pair.real, false)
            }
            flushMailbox(endpoints: true)
            epoch &+= 1
            previous = nil
            previousPTS = nil
            planner.reset()
            print("interpolation: discontinuity (\(reason)); generation history reset")
        }
    }

    /// Drops in-flight work and sensor history. The VT session itself is reused across toggles;
    /// only a resolution/format change or a hard model error rebuilds it.
    func reset() {
        workQueue.async { [self] in
            if let pair = inFlightPair {
                // Keep the pair registered so its callback (or lost timer) can release the VT
                // session. Invalidating emits the real frame once; the late result is discarded.
                if pairScheduler.invalidate() == .releaseReal { pair.emit(pair.real, false) }
            } else {
                pairScheduler.reset()
            }
            flushMailbox(endpoints: true)
            epoch &+= 1
            recoveryEpoch &+= 1
            recoveryPriming = true
            previous = nil
            previousPTS = nil
            planner.reset()
            failed = false
            retryAfter = 0
            cooldown.reset()
        }
    }

    /// Session setup may load a model and take longer than one frame. Prepare it on the VT queue
    /// and emit this frame as real if it is not ready yet; later frames continue without stalling.
    @available(macOS 26.0, *)
    private func startGeneration(_ frame: CVPixelBuffer,
                                 emit: @escaping (CVPixelBuffer, Bool) -> Void) {
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        guard size == (w, h), session != nil, inputPool != nil, outputPool != nil else {
            // Never emit this frame later: newer frames may already have been presented. Warm the
            // session in the background and keep presentation moving with the real frame now.
            remember(frame)
            bumpSetupSkipped()
            emit(frame, false)
            ensureSession(w, h) { _ in }
            return
        }
        submitGeneration(frame, emit: emit)
    }

    @available(macOS 26.0, *)
    private func submitGeneration(_ frame: CVPixelBuffer,
                                  emit: @escaping (CVPixelBuffer, Bool) -> Void) {
        guard let processor = session as? VTFrameProcessor,
              let input = modelInput(frame), let prev = previous,
              let priorPTS = previousPTS, let pool = outputPool else {
            remember(frame)
            bumpSetupSkipped()
            emit(frame, false)
            return
        }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else {
            remember(frame)
            bumpSetupSkipped()
            emit(frame, false)
            return
        }

        // The next frame must interpolate from this real source frame, not from the generated one.
        previous = input
        let sourcePTS = nextPTS
        nextPTS += 4
        previousPTS = CMTime(value: sourcePTS, timescale: 240)
        func ts(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 240) }
        guard let dst = VTFrameProcessorFrame(buffer: out,
                presentationTimeStamp: ts((priorPTS.value + sourcePTS) / 2)),
              let prevFrame = VTFrameProcessorFrame(buffer: prev, presentationTimeStamp: priorPTS),
              let srcFrame = VTFrameProcessorFrame(buffer: input, presentationTimeStamp: ts(sourcePTS)),
              let params = VTLowLatencyFrameInterpolationParameters(
                sourceFrame: srcFrame, previousFrame: prevFrame,
                interpolationPhase: [0.5], destinationFrames: [dst])
        else {
            remember(frame)
            bumpSetupSkipped()
            emit(frame, false)
            return
        }

        let id = pairID
        pairID &+= 1
        let pair = PendingPair(id: id, epoch: epoch, real: frame,
                               started: CACurrentMediaTime(), emit: emit,
                               hold: [input, prev, out, dst, prevFrame, srcFrame, params])
        guard pairScheduler.begin(id) == .hold else {
            remember(frame)
            bumpSetupSkipped()
            emit(frame, false)
            return
        }
        inFlightPair = pair
        counters.lock(); _inFlight = 1; counters.unlock()
        vtQueue.async { [weak self] in
            guard let self else { return }
            processor.process(parameters: params) { [weak self] _, error in
                guard let self else { return }
                self.workQueue.async { self.resolve(pair, output: out, error: error) }
            }
        }

        // Live 1080p inputs complete around p50 15–20 ms. A 20 ms cap is close to the 16.67 ms
        // source interval so a slow result cannot hold the real frame across two source slots.
        deadlineQueue.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
            guard let self else { return }
            self.workQueue.async { self.resolveDeadline(pair) }
        }
        deadlineQueue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            guard let self else { return }
            self.workQueue.async { self.resolveLost(pair) }
        }
    }

    private func resolve(_ pair: PendingPair, output: CVPixelBuffer, error: Error?) {
        guard inFlightPair === pair else { return }
        let elapsed = (CACurrentMediaTime() - pair.started) * 1000
        noteVTExecution(elapsed)
        let outcome = pairScheduler.complete(pair.id)

        inFlightPair = nil
        counters.lock(); _inFlight = 0; counters.unlock()
        if error != nil || pair.epoch != epoch {
            if let error { print("interpolation: failed (\(error)); showing real frames") }
            if error != nil { hardFailure() }
            if outcome == .emitPair { pair.emit(pair.real, false) }
            promoteMailboxIfIdle()
            return
        }
        if outcome == .emitPair {
            CVBufferPropagateAttachments(pair.real, output)
            bumpGenerated()
            cooldown.noteSuccess()
            pair.emit(output, true)
            pair.emit(pair.real, false)
        }
        // Deadline already released the real frame; either way the session is free, so the
        // parked unique picture starts its own generation with zero dropped frames (mechanism A).
        promoteMailboxIfIdle()
    }

    private func resolveDeadline(_ pair: PendingPair) {
        guard inFlightPair === pair else { return }
        guard pairScheduler.expire(pair.id) == .releaseReal else { return }
        let elapsed = (CACurrentMediaTime() - pair.started) * 1000
        if pair.epoch == epoch { noteDeadline(elapsed) }

        pair.emit(pair.real, false)
        bumpSkipped()
        bumpCount(\.skipDeadline)
    }


    private func resolveLost(_ pair: PendingPair) {
        guard inFlightPair === pair else { return }
        if pairScheduler.expire(pair.id) == .releaseReal {
            pair.emit(pair.real, false)
            bumpSkipped()
            bumpCount(\.skipFailure)
        }
        pairScheduler.abandon(pair.id)
        inFlightPair = nil
        counters.lock(); _inFlight = 0; counters.unlock()
        print("interpolation: callback lost; rebuilding session")
        hardFailure()
        promoteMailboxIfIdle()
    }



    @available(macOS 26.0, *)
    private func hardFailure() {
        epoch &+= 1
        sessionRequestID &+= 1  // invalidates a session still being prepared off-queue
        sessionStarting = false
        failed = true
        retryAfter = CACurrentMediaTime() + 1.0
        let old = session
        session = nil
        previous = nil
        previousPTS = nil
        cooldown.hardFailure(at: CACurrentMediaTime(), seconds: 2)
        noteCooldownState()
        counters.lock(); _hardFailures += 1; counters.unlock()
        if let processor = old as? VTFrameProcessor {
            vtQueue.async { processor.endSession() }
        }
    }

    @discardableResult
    private func storeEndpoint(_ frame: CVPixelBuffer) -> Bool {
        guard let input = modelInput(frame) else { return false }
        previous = input
        let pts = nextPTS
        nextPTS += 4
        previousPTS = CMTime(value: pts, timescale: 240)
        return true
    }

    private func remember(_ frame: CVPixelBuffer) {
        if storeEndpoint(frame) { return }
        // HDR conversion needs the 8-bit pool. Warm the session in the background, then store
        // that same frame once; never recurse when the format itself is unsupported.
        if #available(macOS 26.0, *),
           CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange {
            let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
            ensureSession(w, h) { [weak self] ready in
                guard ready else { return }
                self?.storeEndpoint(frame)
            }
        }
    }

    private func modelInput(_ frame: CVPixelBuffer) -> CVPixelBuffer? { to8bit(frame) }

    @available(macOS 26.0, *)
    private func ensureSession(_ w: Int, _ h: Int, _ ready: @escaping (Bool) -> Void) {
        if size == (w, h), session != nil, inputPool != nil, outputPool != nil {
            ready(true)
            return
        }
        if sessionStarting || inFlightPair != nil {
            ready(false)
            return
        }
        sessionStarting = true
        sessionRequestID &+= 1
        let request = sessionRequestID
        let replacing = session
        session = nil
        inputPool = nil
        outputPool = nil
        vtQueue.async { [weak self] in
            guard let self else { return }
            if let processor = replacing as? VTFrameProcessor { processor.endSession() }
            let built = self.makeSession(w, h)
            self.workQueue.async { [weak self] in
                guard let self else { return }
                guard request == self.sessionRequestID else { ready(false); return }
                self.sessionStarting = false
                guard let built else { ready(false); return }
                self.session = built.0
                self.inputPool = built.1
                self.outputPool = built.2
                self.size = (w, h)
                self.previous = nil
                self.previousPTS = nil
                print("interpolation: on, \(w)x\(h), 1 in-between")
                ready(true)
            }
        }
    }

    @available(macOS 26.0, *)
    private func makeSession(_ w: Int, _ h: Int) -> (AnyObject, CVPixelBufferPool, CVPixelBufferPool)? {
        guard let cfg = VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h,
                                                                    numberOfInterpolatedFrames: 1) else {
            print("interpolation: \(w)x\(h) not supported")
            return nil
        }
        let processor = VTFrameProcessor()
        do { try processor.startSession(configuration: cfg) } catch {
            print("interpolation: could not start (\(error))")
            return nil
        }
        func pool(_ attrs: [String: Any]) -> CVPixelBufferPool? {
            var a = attrs
            a[kCVPixelBufferMetalCompatibilityKey as String] = true
            a[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as CFDictionary
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, a as CFDictionary, &p)
            return p
        }
        guard let input = pool(cfg.sourcePixelBufferAttributes),
              let output = pool(cfg.destinationPixelBufferAttributes) else { return nil }
        return (processor, input, output)
    }

    private func bumpGenerated() {
        counters.lock(); _generated += 1; counts.genOK += 1; counters.unlock()
    }
    private func bumpDropped() { counters.lock(); _droppedRepeats += 1; counters.unlock() }
    private func bumpSetupSkipped() {
        counters.lock()
        _skipped += 1
        counts.skipTotal += 1
        counts.skipSetup += 1
        counters.unlock()
    }
    private func bumpDecisionCount(_ decision: FrameGenerationPlan.Decision,
                                   repeatFrame: Bool, stillScene: Bool) {
        counters.lock()
        if stillScene { counts.stillPass += 1 }
        else if repeatFrame { counts.repeatDrop += 1 }
        else { counts.uniqueIn += 1 }
        counters.unlock()
    }
    private func bumpNotReadySkip(failed: Bool, inFlight: Bool, cooling: Bool) {
        counters.lock()
        counts.skipTotal += 1
        _skipped += 1
        if failed { counts.skipFailure += 1 }
        else if inFlight { counts.skipBusy += 1 }
        else if cooling { counts.skipCooldown += 1 }
        else { counts.skipSetup += 1 }
        counters.unlock()
    }

    /// 8-bit frames pass straight through; 10-bit ones are dithered down on the GPU.
    private func to8bit(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        let fmt = CVPixelBufferGetPixelFormatType(frame)
        if fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange { return frame }
        guard fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
              let pool = inputPool else { return nil }
        var dst: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dst)
        guard let dst, let cb = commandQueue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return nil }
        var refs: [CVMetalTexture] = []
        func tex(_ pb: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat) -> MTLTexture? {
            var ref: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, pb, nil, format,
                CVPixelBufferGetWidthOfPlane(pb, plane), CVPixelBufferGetHeightOfPlane(pb, plane), plane, &ref)
            guard let ref else { return nil }
            refs.append(ref)
            return CVMetalTextureGetTexture(ref)
        }
        enc.setComputePipelineState(dither)
        var seed = UInt32(truncatingIfNeeded: nextPTS & 0xffffff)
        enc.setBytes(&seed, length: 4, index: 0)
        for (plane, f16, f8) in [(0, MTLPixelFormat.r16Unorm, MTLPixelFormat.r8Unorm), (1, .rg16Unorm, .rg8Unorm)] {
            guard let s = tex(frame, plane, f16), let d = tex(dst, plane, f8) else { enc.endEncoding(); return nil }
            enc.setTexture(s, index: 0)
            enc.setTexture(d, index: 1)
            enc.dispatchThreads(MTLSize(width: d.width, height: d.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
        }
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        _ = refs
        return dst
    }
}

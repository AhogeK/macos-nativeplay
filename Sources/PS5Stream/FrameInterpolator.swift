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

/// Frame generation target. `off` follows the PS5 stream natively; `fps60` generates one
/// in-between for a 30 fps source in Balanced or Max. 60 fps sources are never generated.
enum InterpolationMode: String, CaseIterable {
    case off
    case fps60 = "60"

    var displayName: String {
        switch self {
        case .off: return "Native"
        case .fps60: return "30→60 generated"
        }
    }

    var next: InterpolationMode {
        switch self {
        case .off: return .fps60
        case .fps60: return .off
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
    private var pairID: UInt64 = 0
    private var inFlightPair: PendingPair?
    private var cooldown = GenerationCooldown()
    private var lastArrivalAt: CFTimeInterval = 0

    private var _inFlight = 0
    private var _lastMs = 0.0
    private var _latencySamples: [Double] = []
    private var _generated = 0
    private var _droppedRepeats = 0
    private var _skipped = 0

    var lastMs: Double { counters.lock(); defer { counters.unlock() }; return _lastMs }
    var generated: Int { counters.lock(); defer { counters.unlock() }; return _generated }
    var droppedRepeats: Int { counters.lock(); defer { counters.unlock() }; return _droppedRepeats }
    var skipped: Int { counters.lock(); defer { counters.unlock() }; return _skipped }
    /// Never calls back into the work queue: stats and the emission queue read this while the
    /// work queue may be busy, so a synchronous dispatch here can stall presentation.
    var inFlightCount: Int { counters.lock(); defer { counters.unlock() }; return _inFlight }

    /// VT latency percentiles for the stats line. A late deadline also records its observed
    /// latency, so this remains representative of the real model cost when results are dropped.
    var latencyStats: String {
        counters.lock()
        let samples = _latencySamples
        counters.unlock()
        guard !samples.isEmpty else { return "—" }
        let sorted = samples.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let p99 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))]
        return String(format: "%.1f/%.1f/%.1f", p50, p95, p99)
    }

    private func noteLatency(_ ms: Double) {
        counters.lock()
        _lastMs = ms
        if _latencySamples.count >= 240 { _latencySamples.removeFirst() }
        _latencySamples.append(ms)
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

    /// Takes each decoded frame. At most one real frame waits for a VT result; a deadline or a
    /// newer source frame releases it immediately, so no token queue can stall presentation.
    func push(_ frame: CVPixelBuffer, repeatFrame: Bool = false, stillScene: Bool = false,
              halfRate: Bool = false, sourceFPS: Int = 0,
              mode: InterpolationMode = .fps60, generate: Bool = true,
              emit: @escaping (CVPixelBuffer, Bool) -> Void) {
        let arrived = CACurrentMediaTime()
        workQueue.async { [self] in
            let now = CACurrentMediaTime()
            if failed && now >= retryAfter { failed = false }
            let interval = lastArrivalAt > 0 ? now - lastArrivalAt : 1.0 / 60.0
            lastArrivalAt = now
            cooldown.observeArrival(now, interval: interval)

            // A newer unique source frame expires a late pair. A still-scene duplicate also
            // expires it, otherwise emitted still frames overtake an earlier pair's generated
            // and real frames. Still-scene releases are expected and do not count as late VT.
            if let pair = inFlightPair, (!repeatFrame || stillScene),
               pairScheduler.expire(pair.id) == .releaseReal {
                pair.emit(pair.real, false)
                bumpSkipped()
                if pair.epoch == epoch, !stillScene, cooldown.markLate(now) {
                    print("interpolation: late results; real-only for 1.5 s")
                }
            }

            let wantsEndpoints = mode != .off && halfRate
            let ready = generate && !failed && inFlightPair == nil && cooldown.allowsGeneration(at: now)
            let decision = planner.decide(
                arrived: arrived, repeatFrame: repeatFrame, stillScene: stillScene,
                halfRate: halfRate, sourceFPS: sourceFPS,
                mode: mode == .off ? .off : .fps60,
                canGenerate: ready)

            switch decision {
            case .drop:
                bumpDropped()
                // Encoded copies of a still picture refresh the endpoint even when dropped.
                if wantsEndpoints && stillScene { remember(frame) }
            case .real:
                if wantsEndpoints { remember(frame) }
                if wantsEndpoints && generate && !ready { bumpSkipped() }
                emit(frame, false)
            case .generated:
                if #available(macOS 26.0, *), ready {
                    startGeneration(frame, emit: emit)
                } else {
                    if wantsEndpoints { remember(frame) }
                    bumpSkipped()
                    emit(frame, false)
                }
            }
        }
    }

    /// Clears only interpolation history after a decoder discontinuity. The VT session and the
    /// cadence latch stay intact; an in-flight result is invalidated by epoch and discarded.
    func noteDiscontinuity(_ reason: String) {
        workQueue.async { [self] in
            if let pair = inFlightPair, pairScheduler.invalidate() == .releaseReal {
                pair.emit(pair.real, false)
            }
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
            epoch &+= 1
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
            bumpSkipped()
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
            bumpSkipped()
            emit(frame, false)
            return
        }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else {
            remember(frame)
            bumpSkipped()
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
            bumpSkipped()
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
            bumpSkipped()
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
        // Controlled 1080p→2160p playback measured VT callbacks at 20.1–21.0 ms. 25 ms is the
        // hard cap: beyond that the generated frame no longer belongs to the source interval.
        deadlineQueue.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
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
        noteLatency(elapsed)
        let outcome = pairScheduler.complete(pair.id)
        inFlightPair = nil
        counters.lock(); _inFlight = 0; counters.unlock()
        if error != nil || pair.epoch != epoch {
            if let error { print("interpolation: failed (\(error)); showing real frames") }
            if error != nil { hardFailure() }
            if outcome == .emitPair { pair.emit(pair.real, false) }
            return
        }
        guard outcome == .emitPair else { return }  // deadline already released the real frame
        CVBufferPropagateAttachments(pair.real, output)
        bumpGenerated()
        cooldown.noteSuccess()
        pair.emit(output, true)
        pair.emit(pair.real, false)
    }

    private func resolveDeadline(_ pair: PendingPair) {
        guard inFlightPair === pair else { return }
        guard pairScheduler.expire(pair.id) == .releaseReal else { return }
        let elapsed = (CACurrentMediaTime() - pair.started) * 1000
        noteLatency(elapsed)
        if pair.epoch == epoch, cooldown.markLate(CACurrentMediaTime()) {
            print("interpolation: late results; real-only for 1.5 s")
        }
        print(String(format: "interpolation: late after %.1f ms; showing real", elapsed))
        pair.emit(pair.real, false)
        bumpSkipped()
    }

    private func resolveLost(_ pair: PendingPair) {
        guard inFlightPair === pair else { return }
        if pairScheduler.expire(pair.id) == .releaseReal {
            pair.emit(pair.real, false)
            bumpSkipped()
        }
        pairScheduler.abandon(pair.id)
        inFlightPair = nil
        counters.lock(); _inFlight = 0; counters.unlock()
        print("interpolation: callback lost; rebuilding session")
        hardFailure()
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
        cooldown.reset()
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

    private func bumpGenerated() { counters.lock(); _generated += 1; counters.unlock() }
    private func bumpDropped() { counters.lock(); _droppedRepeats += 1; counters.unlock() }
    private func bumpSkipped() { counters.lock(); _skipped += 1; counters.unlock() }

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

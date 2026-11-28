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

private final class PendingJob {
    let token: UInt64
    let epoch: UInt64
    let real: CVPixelBuffer
    let started: CFTimeInterval
    let emit: (CVPixelBuffer, Bool) -> Void
    /// VTFrameProcessorFrame/parameters and every source/destination buffer stay alive until the
    /// completion callback has run, even after the presentation deadline has discarded the result.
    let hold: [Any]
    var emitted = false

    init(token: UInt64, epoch: UInt64, real: CVPixelBuffer, started: CFTimeInterval,
         emit: @escaping (CVPixelBuffer, Bool) -> Void, hold: [Any]) {
        self.token = token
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
    private let emitQueue = DispatchQueue(label: "interpolator.emit", qos: .userInteractive)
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
    private var deadlineGate = GenerationDeadlineGate()
    private let emitCondition = NSCondition()
    private var epoch: UInt64 = 0
    private var tokenID: UInt64 = 0
    private var nextEmitToken: UInt64 = 0
    private var inFlightJob: PendingJob?
    private var orphanedJobs: [UInt64: PendingJob] = [:]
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

    /// Takes each decoded frame. Emits each in-between before its real frame, in source order.
    /// `emit` runs on a dedicated serial queue so a late model result cannot let newer frames
    /// overtake older ones. `repeatFrame` and `halfRate` come from FrameCadence.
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
            let wantsEndpoints = mode != .off && halfRate
            let ready = generate && !failed && inFlightJob == nil && cooldown.allowsGeneration(at: now)
            let decision = planner.decide(
                arrived: arrived, repeatFrame: repeatFrame, stillScene: stillScene,
                halfRate: halfRate, sourceFPS: sourceFPS,
                mode: mode == .off ? .off : .fps60,
                canGenerate: ready)

            switch decision {
            case .drop:
                bumpDropped()
                // A still picture has no "new" frame, but its encoded copies still refresh the
                // interpolation endpoint. Keep the session alive so motion can resume immediately.
                if wantsEndpoints && stillScene { remember(frame) }
                return
            case .real:
                if wantsEndpoints { remember(frame) }
                if wantsEndpoints && generate && !ready { bumpSkipped() }
                let token = takeToken()
                scheduleEmission(token, [(frame, false)], emit: emit)
            case .generated:
                if #available(macOS 26.0, *), ready {
                    startGeneration(frame, emit: emit) { [weak self] in
                        guard let self else { return }
                        if wantsEndpoints { self.remember(frame) }
                        self.bumpSkipped()
                        let token = self.takeToken()
                        self.scheduleEmission(token, [(frame, false)], emit: emit)
                    }
                    return
                }
                if wantsEndpoints { remember(frame) }
                bumpSkipped()
                let token = takeToken()
                scheduleEmission(token, [(frame, false)], emit: emit)
            }
        }
    }

    /// Drops in-flight work and sensor history. The VT session itself is reused across toggles;
    /// only a resolution/format change or a hard model error rebuilds it.
    func reset() {
        workQueue.async { [self] in
            epoch &+= 1
            if let job = inFlightJob, deadlineGate.invalidate(job.token), !job.emitted {
                job.emitted = true
                scheduleEmission(job.token, [(job.real, false)], emit: job.emit)
            }
            previous = nil
            previousPTS = nil
            planner.reset()
            failed = false
            retryAfter = 0
            cooldown.reset()
        }
    }

    private func takeToken() -> UInt64 {
        let t = tokenID
        tokenID &+= 1
        return t
    }

    /// Serialises emissions by token. A generated frame's emission is scheduled only after VT
    /// finishes (or its deadline fires), while later real frames queue behind it here.
    private func scheduleEmission(_ token: UInt64, _ frames: [(CVPixelBuffer, Bool)],
                                  emit: @escaping (CVPixelBuffer, Bool) -> Void) {
        emitQueue.async { [self] in
            emitCondition.lock()
            while token != nextEmitToken { emitCondition.wait() }
            for (buffer, generated) in frames { emit(buffer, generated) }
            nextEmitToken &+= 1
            emitCondition.broadcast()
            emitCondition.unlock()
        }
    }

    /// Session setup may load a model and take longer than one frame. Prepare it on the VT queue
    /// and emit this frame as real if it is not ready yet; later frames continue without stalling.
    @available(macOS 26.0, *)
    private func startGeneration(_ frame: CVPixelBuffer,
                                 emit: @escaping (CVPixelBuffer, Bool) -> Void,
                                 fallback: @escaping () -> Void) {
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        ensureSession(w, h) { [weak self] ready in
            guard let self else { return }
            guard ready else { fallback(); return }
            self.submitGeneration(frame, emit: emit, fallback: fallback)
        }
    }

    @available(macOS 26.0, *)
    private func submitGeneration(_ frame: CVPixelBuffer,
                                  emit: @escaping (CVPixelBuffer, Bool) -> Void,
                                  fallback: @escaping () -> Void) {
        guard let processor = session as? VTFrameProcessor,
              let input = modelInput(frame), let prev = previous,
              let priorPTS = previousPTS, let pool = outputPool else { fallback(); return }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { fallback(); return }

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
        else { fallback(); return }

        let token = takeToken()
        let job = PendingJob(token: token, epoch: epoch, real: frame,
                             started: CACurrentMediaTime(), emit: emit,
                             hold: [input, prev, out, dst, prevFrame, srcFrame, params])
        _ = deadlineGate.begin(token)
        inFlightJob = job
        counters.lock(); _inFlight = 1; counters.unlock()
        vtQueue.async { [weak self] in
            guard let self else { return }
            processor.process(parameters: params) { [weak self] _, error in
                guard let self else { return }
                self.workQueue.async { self.resolve(job, output: out, error: error) }
            }
        }
        // Controlled 1080p→2160p playback measured VT callbacks at 20.1–21.0 ms; 20 ms
        // expired before every callback and produced no generated frames. 25 ms keeps the
        // real frame within the source interval while allowing those callbacks to land.
        deadlineQueue.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
            guard let self else { return }
            self.workQueue.async { self.resolveLate(job) }
        }
        deadlineQueue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            guard let self else { return }
            self.workQueue.async { self.resolveLost(job) }
        }
    }

    @available(macOS 26.0, *)
    private func resolve(_ job: PendingJob, output: CVPixelBuffer, error: Error?) {
        guard inFlightJob === job else { return }
        let elapsed = (CACurrentMediaTime() - job.started) * 1000
        counters.lock(); _lastMs = elapsed; _latencySamples.append(elapsed); if _latencySamples.count > 240 { _latencySamples.removeFirst() }; counters.unlock()
        let stale = job.epoch != epoch
        let outcome = deadlineGate.finish(job.token)
        inFlightJob = nil
        counters.lock(); _inFlight = 0; counters.unlock()
        if error != nil || stale {
            if let error { print("interpolation: failed (\(error)); showing real frames") }
            if !stale { hardFailure() }
            if outcome == .generated && !job.emitted {
                job.emitted = true
                scheduleEmission(job.token, [(job.real, false)], emit: job.emit)
            }
            return
        }
        guard outcome == .generated else { return }  // deadline already released the real frame
        job.emitted = true
        CVBufferPropagateAttachments(job.real, output)
        bumpGenerated()
        cooldown.noteSuccess()
        scheduleEmission(job.token, [(output, true), (job.real, false)], emit: job.emit)
    }

    private func resolveLate(_ job: PendingJob) {
        guard inFlightJob === job else { return }
        guard deadlineGate.expire(job.token) else { return }
        let elapsed = (CACurrentMediaTime() - job.started) * 1000
        counters.lock(); _lastMs = elapsed; counters.unlock()
        if job.epoch == epoch, cooldown.markLate(CACurrentMediaTime()) {
            print("interpolation: late results; real-only for 1.5 s")
        }
        print(String(format: "interpolation: late after %.1f ms; showing real", elapsed))
        // Keep inFlightJob set: the VT session is still busy until its callback runs.
        if !job.emitted {
            job.emitted = true
            scheduleEmission(job.token, [(job.real, false)], emit: job.emit)
        }
    }

    private func resolveLost(_ job: PendingJob) {
        guard inFlightJob === job, deadlineGate.activeToken == job.token else { return }
        if !deadlineGate.deadlineFired { resolveLate(job) }
        guard deadlineGate.lose(job.token) else { return }
        inFlightJob = nil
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
        if sessionStarting || inFlightJob != nil {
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

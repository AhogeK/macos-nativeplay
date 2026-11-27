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

final class FrameInterpolator {
    private let device: MTLDevice
    private let queue = DispatchQueue(label: "interpolator", qos: .userInteractive)
    private let commandQueue: MTLCommandQueue
    private let dither: MTLComputePipelineState
    private var textureCache: CVMetalTextureCache!

    private var session: AnyObject?  // VTFrameProcessor (macOS 26+)
    private var size = (0, 0)
    private var capacity = 0

    private var inputPool: CVPixelBufferPool?
    private var outputPool: CVPixelBufferPool?
    private var previous: CVPixelBuffer?  // last frame, 8-bit, as fed to the interpolator
    private var frameIndex: Int64 = 0
    private var failed = false
    private var retryAfter: CFTimeInterval = 0


    /// Milliseconds the last interpolation took, for the stats line.
    private(set) var lastMs = 0.0
    private(set) var generated = 0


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

    /// Takes each decoded frame; calls `emit` with the in-between frame (when there is one) and then
    /// the frame itself. `emit` runs on the interpolator's queue, in order. The second argument is
    /// true for generated in-betweens, false for decoded frames.
    /// `repeatFrame` and `halfRate` come from FrameCadence: in a 30 fps game the repeats carry nothing
    /// new, so they're dropped and the gap is filled with generated frames instead.
    func push(_ frame: CVPixelBuffer, repeatFrame: Bool = false, halfRate: Bool = false,
              mode: InterpolationMode = .fps60, generate: Bool = true,
              completion: (() -> Void)? = nil,
              emit: @escaping (CVPixelBuffer, Bool) -> Void) {
        let arrived = CACurrentMediaTime()
        queue.async { [self] in
            defer { completion?() }
            if failed, CACurrentMediaTime() >= retryAfter { failed = false }
            guard mode != .off else { emit(frame, false); return }
            // Busy model: show the real frame without an in-between, but still on this serial queue
            // so it cannot overtake an older interpolation result. Bypassing the queue here made a
            // late generated frame arrive after a newer real one, which looked like a rewind.
            guard generate else { emit(frame, false); return }
            // A locked 30 fps game arrives as two nearly identical pictures at 60 fps. Take exactly
            // one of each pair when cadence says 30, instead of trusting every repeat comparison:
            // a camera cut can make one duplicate look new, which used to produce 61-63 output
            // frames, overflow the queue and drop in-betweens (visible judder). Decimating here
            // keeps the source at a true 30 and the output at exactly 60.
            if halfRate {
                halfPhase.toggle()
                if !halfPhase { droppedRepeats += 1; return }
            }
            var phases: [Float]
            switch mode {
            case .off:
                phases = []
            case .fps60:
                // One in-between per real pair turns a locked 30 fps source into 60. A game that
                // actually delivers 32–37 new pictures/s would otherwise produce 64–74 frames/s,
                // overflow the two-frame queue and judder. A credit accumulator generates only
                // enough in-betweens to reach 60, so the output rate stays matched to the display.
                if halfRate {
                    if creditMode != .fps60 {
                        creditMode = .fps60
                        generateCredit = 1
                        lastUniqueAt = 0
                    }
                    if lastUniqueAt > 0 {
                        generateCredit = min(generateCredit + (arrived - lastUniqueAt) * 60 - 1, 1.5)
                    }
                    lastUniqueAt = arrived
                    if generateCredit >= 0.5 {
                        generateCredit -= 1
                        phases = [0.5]
                    } else {
                        phases = []
                    }
                } else {
                    creditMode = .fps60
                    phases = []
                }
            }
            if #available(macOS 26.0, *), !failed {
                if phases.isEmpty {
                    remember(frame)  // keep the previous frame for the next generated pair
                } else {
                    // Full 1080p interpolation measured ~15 ms per in-between, inside the 33 ms
                    // 30 fps budget; a 720p model was softer and is no longer needed.
                    interpolate(frame, phases: phases).forEach { emit($0, true) }
                }
            }
            emit(frame, false)
        }
    }
    private(set) var droppedRepeats = 0
    private var creditMode: InterpolationMode?
    private var generateCredit = 1.0
    private var lastUniqueAt = 0.0
    private var halfPhase = false

    /// Forget the previous frame (after a pause, a seek or switching the feature off).
    func reset() {
        queue.async {
            self.previous = nil
            self.creditMode = nil
            self.generateCredit = 1
            self.lastUniqueAt = 0
            self.halfPhase = false
            self.failed = false
            self.retryAfter = 0
        }
    }

    @available(macOS 26.0, *)
    private func interpolate(_ frame: CVPixelBuffer, phases: [Float]) -> [CVPixelBuffer] {
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        let slots = phases.count == 1 ? 1 : 2
        if size != (w, h) || capacity != slots || session == nil {
            guard start(w, h, slots) else { failed = true; return [] }
        }
        guard let processor = session as? VTFrameProcessor, let input = modelInput(frame) else { return [] }
        var keepPrevious = true
        defer { if keepPrevious { previous = input } }
        guard let prev = previous, let pool = outputPool else { return [] }
        var outs: [CVPixelBuffer] = []
        for _ in phases {
            var out: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
            guard let out else { return [] }
            outs.append(out)
        }

        frameIndex += 4
        func ts(_ phase: Float) -> CMTime { CMTime(value: frameIndex - 4 + Int64(phase * 4), timescale: 240) }
        let dst = zip(outs, phases).compactMap { VTFrameProcessorFrame(buffer: $0, presentationTimeStamp: ts($1)) }
        guard dst.count == outs.count,
              let prevFrame = VTFrameProcessorFrame(buffer: prev, presentationTimeStamp: ts(0)),
              let srcFrame = VTFrameProcessorFrame(buffer: input, presentationTimeStamp: ts(1)),
              let params = VTLowLatencyFrameInterpolationParameters(
                sourceFrame: srcFrame, previousFrame: prevFrame,
                interpolationPhase: phases, destinationFrames: dst)
        else { return [] }

        let t0 = CACurrentMediaTime()
        let done = DispatchSemaphore(value: 0)
        var error: Error?
        processor.process(parameters: params) { _, e in error = e; done.signal() }
        if done.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            lastMs = (CACurrentMediaTime() - t0) * 1000
            print("interpolation: timed out after 100 ms; showing real frames")
            failed = true
            retryAfter = CACurrentMediaTime() + 5
            session = nil
            keepPrevious = false
            previous = nil
            return []
        }
        lastMs = (CACurrentMediaTime() - t0) * 1000
        if let error {
            print("interpolation: failed (\(error)); showing real frames")
            failed = true
            retryAfter = CACurrentMediaTime() + 5
            session = nil
            keepPrevious = false
            previous = nil
            return []
        }
        var result: [CVPixelBuffer] = []
        for out in outs {
            let shown = out
            // Same colour description as the source, so the renderer treats it as PQ/BT.2020 when HDR.
            CVBufferPropagateAttachments(frame, shown)
            result.append(shown)
        }
        generated += result.count
        return result
    }

    /// Updates the previous frame without generating anything, so a real-only tick does not leave
    /// the next interpolation spanning two frames.
    @available(macOS 26.0, *)
    private func remember(_ frame: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        if size != (w, h) || session == nil {
            guard start(w, h, 1) else { failed = true; return }
        }
        if let input = modelInput(frame) { previous = input }
    }

    /// The frame the model sees, 8-bit 420v at full size.
    private func modelInput(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        to8bit(frame)
    }

    @available(macOS 26.0, *)
    private func start(_ w: Int, _ h: Int, _ slots: Int) -> Bool {
        (session as? VTFrameProcessor)?.endSession()
        session = nil
        previous = nil

        size = (w, h)
        capacity = slots
        guard let cfg = VTLowLatencyFrameInterpolationConfiguration(frameWidth: w, frameHeight: h,
                                                                    numberOfInterpolatedFrames: slots) else {
            print("interpolation: \(w)x\(h) not supported")
            return false
        }
        let processor = VTFrameProcessor()
        do { try processor.startSession(configuration: cfg) } catch {
            print("interpolation: could not start (\(error))")
            return false
        }
        func pool(_ attrs: [String: Any]) -> CVPixelBufferPool? {
            var a = attrs
            a[kCVPixelBufferMetalCompatibilityKey as String] = true
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, a as CFDictionary, &p)
            return p
        }
        inputPool = pool(cfg.sourcePixelBufferAttributes)
        outputPool = pool(cfg.destinationPixelBufferAttributes)
        session = processor
        print("interpolation: on, \(w)x\(h), \(slots == 1 ? 1 : 3) phase(s)")
        return inputPool != nil && outputPool != nil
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
        var seed = UInt32(truncatingIfNeeded: frameIndex)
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

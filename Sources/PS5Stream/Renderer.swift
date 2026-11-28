// Renders decoded video frames: YCbCr -> RGB (still gamma/PQ encoded) -> MetalFX upscale -> display.
// The layer's colour space tells macOS how to interpret the result (BT.709 for SDR, BT.2100 PQ for HDR),
// so the system does the final mapping to the XDR panel.
//
// Highlight boost (HDR only, H toggles): the PS5 grades for the display it thinks it has, which keeps
// highlights around 400 nits. The XDR panel holds 1000, so everything above a 200-nit knee is
// stretched up to 1000 nits. Below the knee (faces, shadows, mid-tones) nothing changes, the curve
// joins smoothly at the knee, and R, G, B are scaled together so colours keep their hue.

import AppKit
import CoreVideo
import FramePlanning
import Metal
import MetalFX
import MetalPerformanceShaders
import QuartzCore
import simd

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float2 uv; };
struct Uniforms { float3x3 m; float3 offset; float4 boost; float4 chroma; };  // boost: knee, source peak, target peak, on; chroma.x: 0 soft, 1 balanced, 2 sharp; chroma.y: siting shift

constant float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
float3 pqToNits(float3 e) {
    float3 p = pow(max(e, 0.0), 1.0 / m2);
    return 10000.0 * pow(max(p - c1, 0.0) / (c2 - c3 * p), 1.0 / m1);
}
float3 nitsToPQ(float3 n) {
    float3 y = pow(clamp(n / 10000.0, 0.0, 1.0), m1);
    return pow((c1 + c2 * y) / (1.0 + c3 * y), m2);
}
// Identity up to the knee, then a C1-continuous quadratic that sends the source peak to the target.
float expand(float x, float4 b) {
    float knee = b.x, src = b.y, dst = b.z;
    if (x <= knee) return x;
    if (x >= src) return dst + (x - src);
    float a = (src - knee) / (dst - knee);  // slope 1 at the knee
    float t = (x - knee) / (src - knee);
    return knee + (dst - knee) * (a * t + (1.0 - a) * t * t);
}
// Compare mode: the left half of the window shows the standard picture, with a thin divider.
kernel void splitCompose(texture2d<float, access::read> standard [[texture(0)]],
                         texture2d<float, access::write> out [[texture(1)]],
                         constant float4 &white [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    uint mid = out.get_width() / 2;
    if (gid.x > mid + 1 || gid.y >= out.get_height()) return;
    out.write(gid.x + 1 >= mid ? white : standard.read(gid), gid);
}
// Catmull-Rom weights for the four samples at floor(p)-1 ... floor(p)+2. Chroma is a quarter of the
// luma resolution, so a hardware bilinear fetch is a 4x blur on colour edges; this keeps them crisp.
float4 crWeights(float t) {
    float t2 = t * t, t3 = t2 * t;
    return float4(-0.5 * t3 + t2 - 0.5 * t,
                   1.5 * t3 - 2.5 * t2 + 1.0,
                  -1.5 * t3 + 2.0 * t2 + 0.5 * t,
                   0.5 * t3 - 0.5 * t2);
}
// 4-tap Lanczos2 for the sharp chroma option: more bite than Catmull-Rom, still only 16 reads.
float lanczos2(float x) {
    x = abs(x);
    if (x < 1e-4) return 1.0;
    if (x >= 2.0) return 0.0;
    float p = 3.14159265 * x;
    return (2.0 * sin(p) * sin(p * 0.5)) / (p * p);
}
// Chroma is a quarter of the luma resolution. Soft is a plain bilinear fetch (most faithful),
// balanced is Catmull-Rom (crisp edges, the default), sharp is Lanczos2 (more bite, some ringing).
float2 sampleChroma(texture2d<float, access::read> t, float2 uv, int mode, float shift) {
    float2 size = float2(t.get_width(), t.get_height());
    float2 p = uv * size - 0.5 + float2(shift, 0.0);
    int2 i0 = int2(floor(p));
    int2 mx = int2(size) - 1;
    if (mode == 0) {
        float2 f = p - float2(i0);
        int2 a = clamp(i0, int2(0), mx), b = min(i0 + 1, mx);
        float2 c00 = t.read(uint2(a)).rg, c10 = t.read(uint2(b.x, a.y)).rg;
        float2 c01 = t.read(uint2(a.x, b.y)).rg, c11 = t.read(uint2(b)).rg;
        return mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
    }
    float2 f = p - floor(p);
    float2 acc = float2(0.0);
    float wsum = 0.0;
    for (int j = 0; j < 4; j++) {
        for (int i = 0; i < 4; i++) {
            float wx = mode == 2 ? lanczos2(f.x - float(i - 1)) : 0.0;
            float wy = mode == 2 ? lanczos2(f.y - float(j - 1)) : 0.0;
            if (mode != 2) {
                float4 crx = crWeights(f.x), cry = crWeights(f.y);
                wx = crx[i]; wy = cry[j];
            }
            int2 q = clamp(i0 + int2(i - 1, j - 1), int2(0), mx);
            acc += t.read(uint2(q)).rg * (wx * wy);
            wsum += wx * wy;
        }
    }
    return acc / max(wsum, 1e-4);
}
// Contrast-adaptive sharpening after scaling, on luma only. The luma delta is added to R, G and B
// together, so chroma is untouched and edges cannot gain coloured fringes; the local luma range
// keeps halos out.
kernel void cas(texture2d<float, access::read> src [[texture(0)]],
                texture2d<float, access::write> dst [[texture(1)]],
                constant float &strength [[buffer(0)]],
                uint2 gid [[thread_position_in_grid]]) {
    uint w = src.get_width(), h = src.get_height();
    uint2 l = uint2(gid.x > 0 ? gid.x - 1 : 0, gid.y);
    uint2 r = uint2(gid.x + 1 < w ? gid.x + 1 : w - 1, gid.y);
    uint2 u = uint2(gid.x, gid.y > 0 ? gid.y - 1 : 0);
    uint2 d = uint2(gid.x, gid.y + 1 < h ? gid.y + 1 : h - 1);
    float3 yw = float3(0.2126, 0.7152, 0.0722);
    float3 c = src.read(gid).rgb;
    float3 n = src.read(u).rgb, s = src.read(d).rgb, e = src.read(r).rgb, wv = src.read(l).rgb;
    float y = dot(c, yw);
    float yb = (dot(n, yw) + dot(s, yw) + dot(e, yw) + dot(wv, yw)) * 0.25;
    float yn = min(min(dot(n, yw), dot(s, yw)), min(dot(e, yw), dot(wv, yw)));
    float yx = max(max(dot(n, yw), dot(s, yw)), max(dot(e, yw), dot(wv, yw)));
    float sharpY = clamp(y + (y - yb) * (strength * 2.0), min(yn, y), max(yx, y));
    dst.write(float4(clamp(c + (sharpY - y), 0.0, 1.0), 1.0), gid);
}
vertex VOut vmain(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}
fragment float4 fmain(VOut in [[stage_in]],
                      texture2d<float> luma [[texture(0)]],
                      texture2d<float, access::read> chroma [[texture(1)]],
                      constant Uniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 cbcr = sampleChroma(chroma, in.uv, int(u.chroma.x + 0.5), u.chroma.y);
    float3 ycc = float3(luma.sample(s, in.uv).r, cbcr) - u.offset;
    float3 rgb = saturate(u.m * ycc);
    if (u.boost.w > 0.5) {
        float3 lin = pqToNits(rgb);
        float peak = max(lin.r, max(lin.g, lin.b));
        if (peak > u.boost.x) rgb = nitsToPQ(lin * (expand(peak, u.boost) / peak));
    }
    return float4(rgb, 1.0);
}
fragment float4 presentF(VOut in [[stage_in]],
                         texture2d<float> src [[texture(0)]],
                         constant float &deband [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float4 c = src.sample(s, in.uv);
    if (deband > 0.0) {
        float2 p = floor(in.pos.xy);
        float n = fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453) - 0.5;
        c.rgb = saturate(c.rgb + n * deband);
    }
    return c;
}
"""

private struct Uniforms {
    var m: simd_float3x3
    var offset: simd_float3
    var boost = simd_float4(0, 0, 0, 0)
    var chroma = simd_float4(1, 0, 0, 0)

}


/// One displayed frame's path through the pipeline. Mutated on the main thread only.
private final class FrameTrace {
    enum GPUStage: Int, Hashable { case start, neural, lanczos, post, blit }
    let decodeAt: CFTimeInterval
    let cadenceAt: CFTimeInterval
    let tickAt: CFTimeInterval
    let targetAt: CFTimeInterval
    let generated: Bool
    var drawableAt: CFTimeInterval = 0
    var emittedAt: CFTimeInterval = 0
    var submitAt: CFTimeInterval = 0
    var gpuStartAt: CFTimeInterval = 0
    var gpuEndAt: CFTimeInterval = 0
    var gpuDoneAt: CFTimeInterval = 0
    var callbackAt: CFTimeInterval = 0
    var presentedAt: CFTimeInterval = 0
    var presentedRaw: CFTimeInterval = 0
    var presentedFallback = false
    /// Main-thread only: prevents duplicate global-sample recording from presented/completion handlers.
    var didRecordGlobalPresent = false
    var gpu: [GPUStage: CFTimeInterval] = [:]

    init(decodeAt: CFTimeInterval, cadenceAt: CFTimeInterval, tickAt: CFTimeInterval,
         targetAt: CFTimeInterval, generated: Bool) {
        self.decodeAt = decodeAt
        self.cadenceAt = cadenceAt
        self.tickAt = tickAt
        self.targetAt = targetAt
        self.generated = generated
    }
}

final class RenderView: NSView {
    var onKey: ((UInt16, Bool) -> Void)?
    enum PresentProbe: String {
        case direct, link
    }
    /// How the stream is enlarged (U cycles). Neural modes run FSRCNNX on luma for a sharp 2x frame;
    /// MetalFX/bilinear scale directly. Output resolution decides whether a 2x target exists.
    enum Upscale: String, CaseIterable { case neuralHQ = "Neural HQ", neuralFast = "Neural fast", metalFX = "MetalFX", bilinear }
    /// How chroma is reconstructed when the 4:2:0 planes are converted to RGB.
    enum ChromaFilter: String, CaseIterable {
        case soft, balanced, sharp
        var displayName: String { ["Soft", "Balanced", "Sharp"][Self.allCases.firstIndex(of: self)!] }
        var shaderIndex: Int32 { Int32(Self.allCases.firstIndex(of: self)!) }
    }
    private(set) var chromaFilter = ChromaFilter(rawValue: UserDefaults.standard.string(forKey: "chromaFilter") ?? "") ?? .balanced

    private(set) var upscale = Upscale(rawValue: UserDefaults.standard.string(forKey: "upscale") ?? "") ?? .neuralHQ
    private var useMetalFX: Bool { upscale == .metalFX }
    private lazy var neuralHQ = NeuralUpscaler(device: device, network: fsrcnnxHQ)
    private lazy var neuralFast = NeuralUpscaler(device: device, network: fsrcnnxFast)
    private var lumaOutTexture: MTLTexture?  // neural 2x luma, resized to the window
    /// Stretch HDR highlights to the panel's sustained 1000 nits (H toggles).
    private(set) var highlightBoost = true
    /// What the stream is actually sending, not what the boost switch would do.
    private(set) var streamHDR = false
    /// The scaler that actually ran last, so the panel can show reality instead of the chosen name.
    private(set) var activeScaler = "—"
    /// Decoded stream size and the resolution the picture was actually rendered at. The drawable is
    /// larger (the layer includes letterbox bars); this is what the game content is.
    private(set) var sourceSize = (0, 0)
    private(set) var contentSize = (0, 0)
    var contentResolution: String {
        guard sourceSize.0 > 0, contentSize.0 > 0 else { return "—" }
        if contentSize.0 == sourceSize.0 && contentSize.1 == sourceSize.1 {
            return "\(sourceSize.1 >= 2160 ? "4K" : sourceSize.1 >= 1440 ? "2K" : "\(sourceSize.1)p") native"
        }
        let factor = Double(contentSize.0) / Double(sourceSize.0)
        let target = contentSize.1 >= 2160 ? "2160p (4K)" : contentSize.1 >= 1440 ? "1440p (2K)" : "\(contentSize.1)p"
        return String(format: "%dp → %@ · %.2fx", sourceSize.1, target, factor)
    }
    /// Brightest the source has been recently (nits), from the decoder. The curve maps this to 1000.
    var sourcePeakNits: Double = 400
    private let boostKnee: Float = 200, boostTarget: Float = 1000
    /// Smooth out banding and blocky gradients before upscaling (D toggles, remembered).
    private(set) var cleanup: Bool = {
        let d = UserDefaults.standard
        if d.bool(forKey: "stage2DebandV1") {
            return d.object(forKey: "cleanup") as? Bool ?? true
        }
        d.set(true, forKey: "cleanup")
        d.set(true, forKey: "stage2DebandV1")
        return true
    }()
    /// Add one display-code-level of stable noise in the final pass so the 8-bit source steps
    /// break up instead of forming hard gradients. This changes no transfer curve or colour tag.
    private(set) var deband = UserDefaults.standard.object(forKey: "deband") as? Bool ?? false
    /// Contrast-adaptive sharpening after scaling, 0...1 (K or the settings panel).
    private(set) var sharpness = UserDefaults.standard.object(forKey: "sharpness") as? Float ?? 0
    var sharpnessValue: Float { sharpness }
    private lazy var cleaner = ArtifactCleaner(device: device)
    /// Split screen (C toggles): left half is plain bilinear scaling of the raw stream, with no clean-up or
    /// boost; right half is the full pipeline. For demos and for judging the settings.
    private(set) var compare = false
    private var compareTexture: MTLTexture?
    /// Clarity, contrast, vibrance and a light grade on the upscaled frame (L toggles, remembered).
    private(set) var enhanceLook = UserDefaults.standard.bool(forKey: "enhancedLook")
    private lazy var look = EnhancedLook(device: device)
    /// Learned "real camera" light and colour (G toggles, remembered); strength 0...1.5, 1 = as trained.
    private(set) var aiGrade = UserDefaults.standard.bool(forKey: "aiGrade")
    private(set) var aiGradeStrength = UserDefaults.standard.object(forKey: "aiGradeStrength") as? Float ?? 1.0
    private lazy var grade = NeuralGrade(device: device)
    private var splitCompose: MTLComputePipelineState!
    private var casPipeline: MTLComputePipelineState!
    /// Records the window's picture to ~/Movies (R toggles).
    private(set) lazy var recorder = Recorder(device: device)

    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var queue = device.makeCommandQueue()!
    private let metalLayer = CAMetalLayer()
    private var textureCache: CVMetalTextureCache!
    private var pipeline: MTLRenderPipelineState!
    /// Final pass into the drawable, used instead of a blit so framebufferOnly can stay on.
    private var presentPipeline: MTLRenderPipelineState!
    private var scaler: MTLFXSpatialScaler?
    private var scalerHDR: Bool?
    private lazy var bilinear = MPSImageBilinearScale(device: device)
    // Downscaling (e.g. a 4K stream into a 3024-wide window) needs a proper filter; bilinear aliases.
    private lazy var lanczos = MPSImageLanczosScale(device: device)
    private var rgbTexture: MTLTexture?
    private var outputTexture: MTLTexture?
    /// Native only: the 1080p picture scaled once to the drawable's picture area by Lanczos.
    private var presentTexture: MTLTexture?
    /// CAS destination. Sharpening reads `outputTexture` and writes here, so neighbouring threads never
    /// see each other's partially sharpened pixels (an in-place read_write texture has no such ordering).
    private var sharpenTexture: MTLTexture?
    private var displayLink: CADisplayLink?
    private var activity: NSObjectProtocol?
    private var occlusionObserver: NSObjectProtocol?
    private var viewVisible = true
    private var skippedInvisible = 0
    private(set) var presentProbe: PresentProbe = .link
    private var displaySyncSetting: Bool?
    private var terminationObserver: NSObjectProtocol?
    private lazy var directRenderQueue = DispatchQueue(label: "ps5stream.direct-present", qos: .userInteractive)
    private let directWake = DispatchSemaphore(value: 0)
    private var directLoopStarted = false
    private var directStop = false
    private lazy var renderQueue = DispatchQueue(label: "ps5stream.render", qos: .userInteractive)
    private let renderWake = DispatchSemaphore(value: 0)
    private var renderStop = false
    private var renderRequestedAt: CFTimeInterval = 0
    private var renderTargetAt: CFTimeInterval = 0
    private var renderLinkDuration: CFTimeInterval = 1.0 / 60.0
    private var directFrame: QueuedFrame?
    private let presentLock = NSLock()
    private var layerIsHDR: Bool?
    /// Main-thread-only view geometry, cached so the render queue never touches AppKit.
    private var cachedHasWindow = false
    private var cachedScale: CGFloat = 2
    private var cachedLayerSize = (2, 2)
    private var cachedMaxFPS: Double = 60
    private var warnedFormat = false
    private let lock = NSLock()
    private let statsLock = NSLock()

    private struct StatsSnapshot {
        let contentResolution: String
        let gameFPS: Int
        let interpolating: Bool
        let vtStats: String
        let interpSkipped: Int
        let isRecording: Bool
    }

    private struct QueuedFrame {
        let buffer: CVPixelBuffer
        let decodeAt: CFTimeInterval
        let cadenceAt: CFTimeInterval
        let generated: Bool
        var emittedAt: CFTimeInterval = 0
        var submittedAt: CFTimeInterval { decodeAt }
    }
    /// Decoded frames waiting for a screen refresh. Wi-Fi delivers frames in bursts, so keeping only
    /// the newest one threw away the first of every pair; a short queue shows both on successive
    /// refreshes instead. Capped so a slow display can't build up latency.
    private var pending: [QueuedFrame] = []
    private let maxQueued = 2
    /// Restore the old six-frame interpolation queue for unstable Wi-Fi (--buffered).
    private(set) var buffered = false
    /// 0 keeps the decoded stream's own resolution; 1440/2160 render a fixed 16:9 target.
    private(set) var outputHeight = (UserDefaults.standard.object(forKey: "outputHeight") as? NSNumber)?.intValue ?? 0
    private var queuePeak = 0
    private var frameGapSince: CFTimeInterval = 0
    private var maxFrameGapMs = 0.0
    private var frameGapSamples = 0
    private var emitGapSamples: [Double] = []
    private var realAgeSamples: [Double] = []
    private var presentGapSamples: [Double] = []
    private var squeezedPresents = 0
    private var lastPresentSampleAt: CFTimeInterval = 0
    private var droppedGenerated = 0
    private var droppedReal = 0
    private var queueLimit: Int {
        // The transport delivers the 60 fps stream in pairs over Wi-Fi. With a limit of one, the
        // second picture of every pair was dropped before it reached the screen, so native
        // playback showed 30 fps. Three slots keep a pair plus one in reserve.
        guard interpolating else { return 3 }
        if buffered { return maxQueued + 4 }
        switch interpolationMode {
        case .fps120: return 4
        case .off: return maxQueued
        }
    }

    /// I cycles Native and fixed 60→120 generation. The transport is always 1080p60.
    private(set) var interpolationMode: InterpolationMode = {
        if let raw = UserDefaults.standard.string(forKey: "interpolateMode") {
            if raw == "90" || raw == "120" { return .fps120 }
            if let mode = InterpolationMode(rawValue: raw) { return mode }
        }
        if let old = UserDefaults.standard.object(forKey: "interpolate") as? Bool { return old ? .fps120 : .off }
        return .off  // frame generation is opt-in; it can smear detail at 30 fps
    }()
    /// Created only when frame generation is enabled: native playback must never build a VT
    /// session, and the frame path must not trigger a lazy initializer. The reference is read from
    /// the render, heartbeat and telemetry queues, so it has its own lock (the state lock is held
    /// while some of those reads happen).
    private let interpolatorLock = NSLock()
    private var _interpolator: FrameInterpolator?
    private var interpolator: FrameInterpolator? {
        get { interpolatorLock.lock(); defer { interpolatorLock.unlock() }; return _interpolator }
        set { interpolatorLock.lock(); _interpolator = newValue; interpolatorLock.unlock() }
    }
    private func ensureInterpolator() -> FrameInterpolator? {
        interpolatorLock.lock()
        defer { interpolatorLock.unlock() }
        if let _interpolator { return _interpolator }
        let created = FrameInterpolator(device: device)
        _interpolator = created
        return created
    }
    private var interpolationAllowed: Bool {
        switch interpolationMode {
        case .off: return false
        case .fps120: return power != .cool
        }
    }
    var interpolating: Bool {
        interpolationMode != .off && FrameInterpolator.isSupported && interpolationAllowed
    }
    private var wasInterpolating = false
    /// Source-gap detection only clears interpolation history; it never infers game FPS.
    let cadence = FrameCadence()

    // MARK: - Power

    /// How hard the GPU works (E cycles, remembered). The Mac also steps down on its own when macOS
    /// reports it's getting hot, and goes to Cool on battery or in Low Power Mode; plugging the charger
    /// back in restores the chosen mode.
    /// GPU work per frame on the M5 Pro at full clock (busy % is misleading: the GPU clocks down):
    ///   Max:      60→120 frame generation + Neural HQ on real frames; generation dominates
    ///   Balanced: Neural HQ, 60 fps (~5.5 ms per frame)
    ///   Cool:     Neural fast, 60 fps (~3 ms per frame)
    enum Power: Int, CaseIterable, Comparable {
        case cool, balanced, max
        static func < (a: Power, b: Power) -> Bool { a.rawValue < b.rawValue }
        var name: String { ["Cool", "Balanced", "Max"][rawValue] }
    }
    private var powerChoice: Power = Power(rawValue: UserDefaults.standard.object(forKey: "power") as? Int ?? Power.balanced.rawValue) ?? .balanced
    /// What heat and Low Power Mode currently allow.
    private var powerCap: Power {
        if ProcessInfo.processInfo.isLowPowerModeEnabled || PowerSource.onBattery { return .cool }
        switch ProcessInfo.processInfo.thermalState {
        case .critical: return .cool
        case .serious: return .balanced
        default: return .max
        }
    }
    var power: Power { min(powerChoice, powerCap) }
    private var loggedPower: Power?
    private var received = 0
    private var dropped = 0
    private var latencySamples: [Double] = []

    private var interpBacklog = 0
    private let telemetryQueue = DispatchQueue(label: "ps5stream.telemetry", qos: .userInitiated)
    private let heartbeatQueue = DispatchQueue(label: "ps5stream.heartbeat", qos: .utility)
    private var heartbeatTimer: DispatchSourceTimer?
    private var lastWatchdogDecodeAt: CFTimeInterval = 0
    private var lastWatchdogEmitAt: CFTimeInterval = 0
    private var lastSourceDecodeAt: CFTimeInterval = 0
    private var failDescribe = 0
    private var failTexture = 0
    private var failPrepare = 0
    private var failCommandBuffer = 0
    private var failEncoder = 0
    private var skipNoPending = 0
    private var skipThrottle = 0
    private var presentationGate = PresentationGate()
    private var lastNoPendingSample = 0
    private var lastThrottleSample = 0
    private var cbCommitted = 0
    private var cbCompleted = 0
    private var cbStatusErrors = 0
    private var presCallbacks = 0
    private var presTimeZeroFallbacks = 0
    private var heartbeatPresented = 0
    private var presented = 0
    private var gpuMsSum = 0.0
    private var lastStats = CACurrentMediaTime()
    var extraStats: ((Double) -> String)?
    /// P0a measurement only: per-frame decode/cadence/queue/GPU/display timestamps.
    var traceLatency = false
    private var traceSamples: [FrameTrace] = []
    private var traceAnomalies = 0
    private var traceEvent: MTLSharedEvent?
    private var traceListener: MTLSharedEventListener?
    private var traceSignalValue: UInt64 = 1

    // Temporary probe: bounded rings keep a long A/B run flat in memory. Capacity covers 90 s at 120 fps.
    private static let percentileCapacity = 16384
    private var globalDecPresent = [Double](repeating: 0, count: RenderView.percentileCapacity)
    private var globalDecPresentCount = 0
    private var globalDecPresentIndex = 0
    private var globalPresentTotal = 0
    private var globalPresentFallbacks = 0
    private var directSourceGapSamples: [Double] = []
    private var directDecodeEmitSamples: [Double] = []
    private var directEmitDisplaySamples: [Double] = []
    private var directDisplayGapSamples: [Double] = []
    private var lastDirectDecodeAt: CFTimeInterval = 0
    private var lastDirectPresentAt: CFTimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)

        let lib = try! device.makeLibrary(source: shaderSource, options: nil)
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = lib.makeFunction(name: "vmain")
        pd.fragmentFunction = lib.makeFunction(name: "fmain")
        pd.colorAttachments[0].pixelFormat = .rgba16Float
        pipeline = try! device.makeRenderPipelineState(descriptor: pd)
        let ppd = MTLRenderPipelineDescriptor()
        ppd.vertexFunction = lib.makeFunction(name: "vmain")
        ppd.fragmentFunction = lib.makeFunction(name: "presentF")
        ppd.colorAttachments[0].pixelFormat = .rgba16Float
        presentPipeline = try! device.makeRenderPipelineState(descriptor: ppd)
        splitCompose = try! device.makeComputePipelineState(function: lib.makeFunction(name: "splitCompose")!)
        casPipeline = try! device.makeComputePipelineState(function: lib.makeFunction(name: "cas")!)

        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        // Direct-to-display needs an opaque render-target-only drawable. The final pass owns
        // the letterbox bars, so the drawable may cover the whole 16:10 window.
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.contentsGravity = .resize
        metalLayer.maximumDrawableCount = 3
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        wantsLayer = true
        layer = metalLayer
        PowerSource.startWatching()
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "PS5Stream remote video presentation")
        let heartbeat = DispatchSource.makeTimerSource(queue: heartbeatQueue)
        heartbeat.schedule(deadline: .now() + 1, repeating: 1)
        heartbeat.setEventHandler { [weak self] in self?.heartbeatTick() }
        heartbeat.resume()
        heartbeatTimer = heartbeat
        startRenderLoop()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        heartbeatTimer?.cancel()
        displayLink?.invalidate()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        lock.lock()
        renderStop = true
        directStop = true
        lock.unlock()
        renderWake.signal()
        directWake.signal()
    }


    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Cursor

    /// Transparent cursor shown over the video in full screen, so the pointer never sits on the game.
    private static let blankCursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)
    private var fullScreenObservers: [NSObjectProtocol] = []

    private var isFullScreen: Bool { window?.styleMask.contains(.fullScreen) ?? false }

    /// While the settings panel is open the pointer stays visible, so it can be used in full screen.
    var keepsCursor = false {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    override func resetCursorRects() {
        if isFullScreen && !keepsCursor { addCursorRect(bounds, cursor: Self.blankCursor) }
    }

    private func fullScreenChanged() {
        window?.invalidateCursorRects(for: self)
        if isFullScreen {
            NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        }
        if isFullScreen && !keepsCursor { NSCursor.setHiddenUntilMouseMoves(true) }  // takes effect without waiting for a move
    }

    /// Temporary probe switch. Must be called before the view is installed in a window.
    func configurePresentation(present: PresentProbe, displaySync: Bool?) {
        presentProbe = present
        print("render: present probe \(present == .direct ? "direct" : "link")")
        if let displaySync {
            displaySyncSetting = displaySync
            metalLayer.displaySyncEnabled = displaySync
            print("render: displaySync \(displaySync ? "on" : "off")")
        }
        if terminationObserver == nil {
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.printProbeSummary() }
        }
        guard present == .direct else { return }
        print("probe: settings and keyboard changes are ignored for the direct probe")
        startDirectRenderLoop()
    }

    private func startRenderLoop() {
        renderQueue.async { [weak self] in
            while true {
                guard let self else { return }
                self.renderWake.wait()
                // Coalesce display-link ticks that arrived while a frame was being encoded.
                while self.renderWake.wait(timeout: .now()) == .success {}
                self.lock.lock()
                if self.renderStop { self.lock.unlock(); return }
                guard self.presentProbe == .link, self.cachedHasWindow else {
                    self.lock.unlock()
                    continue
                }
                let tickAt = self.renderRequestedAt
                let targetAt = self.renderTargetAt
                let duration = self.renderLinkDuration
                self.lock.unlock()
                guard tickAt > 0 else { continue }
                self.renderFromDisplayLink(tickAt: tickAt, targetAt: targetAt, duration: duration)
            }
        }
    }

    private func startDirectRenderLoop() {
        guard !directLoopStarted else { return }
        directLoopStarted = true
        directRenderQueue.async { [weak self] in
            guard let self else { return }
            while true {
                self.directWake.wait()
                self.lock.lock()
                let stop = self.directStop
                self.lock.unlock()
                if stop { break }
                self.lock.lock()
                let hasWindow = self.cachedHasWindow
                self.lock.unlock()
                guard hasWindow else { continue }
                self.lock.lock()
                let frame = self.directFrame
                self.directFrame = nil
                self.lock.unlock()
                guard var frame else { continue }
                frame.emittedAt = CACurrentMediaTime()
                guard let drawable = self.metalLayer.nextDrawable() else {
                    self.lock.lock()
                    self.noDrawable += 1
                    self.lock.unlock()
                    continue
                }
                _ = self.renderFrame(frame: frame, drawable: drawable,
                                     tickAt: frame.emittedAt, targetAt: 0)
            }
        }
    }

    /// `CADisplayLink` only records the request and wakes the dedicated render queue. Drawable
    /// acquisition and Metal encoding happen on `renderQueue`, never on the main run loop.
    @objc private func displayLinkTick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let targetAt = link.targetTimestamp
        let duration = link.duration > 0 ? link.duration : 1.0 / 60.0
        lock.lock()
        ticks += 1
        renderRequestedAt = now
        renderTargetAt = targetAt
        renderLinkDuration = duration
        // Occlusion must not stop presentation: macOS can report `visible=no` while the window is
        // still on screen and the user is actively playing. `allowsNextDrawableTimeout` already
        // bounds a hidden drawable request, so keep draining the live stream.
        let shouldWake = presentProbe == .link && window != nil
        lock.unlock()
        if shouldWake { renderWake.signal() }
    }

    private func renderFromDisplayLink(tickAt: CFTimeInterval, targetAt: CFTimeInterval,
                                       duration: CFTimeInterval) {
        lock.lock()
        guard !renderStop, presentProbe == .link, cachedHasWindow else { lock.unlock(); return }
        let beatsPerPicture = max(1, Int((1.0 / 60.0 / duration).rounded()))
        if !interpolating {
            // Native playback shows one picture per 60 Hz source interval. After a present, skip
            // only the immediate next beat: a picture that arrives late then shows up on the
            // following beat instead of waiting a whole extra interval. Counting beats rather
            // than comparing timestamps keeps the cadence exact against a 59.94 fps source.
            if nativeCooldownBeats > 0 {
                nativeCooldownBeats -= 1
                skipThrottle += 1
                lock.unlock()
                return
            }
        } else if interpolationMode == .fps120,
                  !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: duration) {
            // Fixed 60→120 presents every display beat. On a 120 Hz panel this exposes the
            // generated frame; on 60 Hz it naturally stays at 60.
            // Pacing reads only the display link's target clock: `nextDrawable`/encode jitter
            // after the fact can no longer steal the next beat (B secondary fix).
            skipThrottle += 1
            lock.unlock()
            return
        }
        guard !pending.isEmpty else {
            skipNoPending += 1
            lock.unlock()
            return
        }
        var frame = pending.removeFirst()
        let backlogAfterPop = pending.count
        lock.unlock()
        frame.emittedAt = tickAt
        presentLock.lock()
        guard let drawable = metalLayer.nextDrawable() else {
            presentLock.unlock()
            lock.lock()
            noDrawable += 1
            lock.unlock()
            return
        }
        let rendered = renderFrame(frame: frame, drawable: drawable,
                                   tickAt: tickAt, targetAt: targetAt)
        presentLock.unlock()
        lock.lock()
        if rendered {
            presentationGate.notePresented(targetAt: targetAt)
            lastPresentAt = CACurrentMediaTime()
            if !interpolating {
                // Two tiers: two presents at the limit edge, or four presents with one stuck
                // picture. Either one spends the free beat; both reset the streaks.
                let drain = NativeDrainPolicy.update(nativeDrainState,
                                                     backlogAfterPop: backlogAfterPop)
                nativeDrainState = drain.state
                nativeCooldownBeats = drain.drain ? 0 : max(0, beatsPerPicture - 1)
            }
        } else { dropped += 1 }
        lock.unlock()
    }
    override func layout() {
        super.layout()
        cacheGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        cacheGeometry()
    }

    /// Reads the main-thread-only geometry once and publishes it to the render queue. AppKit and
    /// CAMetalLayer properties are never touched from a background queue.
    private func cacheGeometry() {
        let scale = window?.backingScaleFactor ?? 2
        let w = max(2, Int(bounds.width * scale) & ~1)
        let h = max(2, Int(bounds.height * scale) & ~1)
        let fps = Double(window?.screen?.maximumFramesPerSecond ?? 60)
        lock.lock()
        cachedHasWindow = window != nil
        let oldScale = cachedScale
        cachedScale = scale
        cachedLayerSize = (w, h)
        cachedMaxFPS = max(1, fps)
        lock.unlock()
        if metalLayer.contentsScale != scale {
            if oldScale != scale {
                print(String(format: "render: layer contentsScale %.1f -> %.1f (bounds %.0f×%.0f)",
                             oldScale, scale, bounds.width, bounds.height))
            }
            metalLayer.contentsScale = scale
        }
        let next = CGSize(width: w, height: h)
        if metalLayer.drawableSize != next { metalLayer.drawableSize = next }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cacheGeometry()
        fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        fullScreenObservers = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in
                self?.fullScreenChanged()
            }
        }
        guard let window else {
            displayLink?.invalidate()
            displayLink = nil
            return
        }
        let visible = window.occlusionState.contains(.visible)
        lock.lock()
        viewVisible = visible
        lock.unlock()
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            self?.lock.lock()
            self?.viewVisible = window.occlusionState.contains(.visible)
            self?.lock.unlock()
        }
        guard presentProbe == .link, displayLink == nil else { return }
        let dl = self.displayLink(target: self, selector: #selector(displayLinkTick(_:)))
        dl.preferredFrameRateRange = preferredFrameRateRange()
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    private func preferredFrameRateRange() -> CAFrameRateRange {
        let hz = Float(window?.screen?.maximumFramesPerSecond ?? 60)
        return CAFrameRateRange(minimum: min(60, hz), maximum: hz, preferred: hz)
    }

    // MARK: - Settings (keys and the settings panel both go through these)

    /// Called after any setting changes, so the settings panel can show it.
    var onSettingsChanged: (() -> Void)?
    /// S (or Cmd-,) shows and hides the settings panel.
    var onToggleSettings: (() -> Void)?

    private func rejectProbeSetting(_ name: String) -> Bool {
        guard presentProbe == .direct else { return false }
        print("probe: \(name) ignored; settings are locked during the direct probe")
        return true
    }

    func setUpscale(_ u: Upscale) {
        if rejectProbeSetting("upscale") { return }
        upscale = u
        UserDefaults.standard.set(u.rawValue, forKey: "upscale")
        print("render: upscaling with \(upscale.rawValue)")
        onSettingsChanged?()
    }
    func setInterpolation(_ mode: InterpolationMode) {
        if rejectProbeSetting("interpolation") { return }
        if mode != .off && !FrameInterpolator.isSupported {
            print("render: frame interpolation needs macOS 26")
            return
        }
        interpolationMode = mode
        interpolator?.reset()
        cadence.reset()
        UserDefaults.standard.set(mode.rawValue, forKey: "interpolateMode")
        print("render: frame generation \(mode.displayName)")
        onSettingsChanged?()
    }
    func setChromaFilter(_ f: ChromaFilter) {
        if rejectProbeSetting("chroma filter") { return }
        chromaFilter = f
        UserDefaults.standard.set(f.rawValue, forKey: "chromaFilter")
        print("render: chroma filter \(f.displayName)")
        onSettingsChanged?()
    }
    func setBuffered(_ on: Bool) {
        if rejectProbeSetting("queue mode") { return }
        buffered = on
        print("render: queue \(on ? "buffered (up to 6 frames)" : "low-latency")")
    }
    func setOutputHeight(_ height: Int) {
        if rejectProbeSetting("output height") { return }
        outputHeight = [0, 1440, 2160].contains(height) ? height : 0
        UserDefaults.standard.set(outputHeight, forKey: "outputHeight")
        print("render: output \(outputHeight == 0 ? "native" : "\(outputHeight)p")")
        onSettingsChanged?()
    }
    func setPower(_ p: Power) {
        if rejectProbeSetting("power mode") { return }
        powerChoice = p
        UserDefaults.standard.set(p.rawValue, forKey: "power")
        print("render: power mode \(p.name)" + (power != p ? " (limited to \(power.name) by \(powerLimitReason))" : ""))
        onSettingsChanged?()
    }
    var chosenPower: Power { powerChoice }
    /// Why the power mode is below the chosen one (empty when it isn't).
    var powerLimitReason: String {
        if power == powerChoice { return "" }
        return PowerSource.onBattery ? "battery" : ProcessInfo.processInfo.isLowPowerModeEnabled ? "Low Power Mode" : "heat"
    }
    func setCleanup(_ on: Bool) {
        if rejectProbeSetting("clean-up") { return }
        cleanup = on
        UserDefaults.standard.set(on, forKey: "cleanup")
        print("render: artifact clean-up \(on ? "on" : "off")")
        onSettingsChanged?()
    }
    func setDeband(_ on: Bool) {
        if rejectProbeSetting("deband") { return }
        deband = on
        UserDefaults.standard.set(on, forKey: "deband")
        print("render: gradient deband \(on ? "on" : "off")")
        onSettingsChanged?()
    }

    /// Stage 0 diagnostic: dump the next decoded frame's planes and colour attachments.
    func armFrameDump() { FrameDump.arm() }
    func setSharpness(_ s: Float) {
        if rejectProbeSetting("sharpness") { return }
        sharpness = min(max(s, 0), 1)
        print(String(format: "render: sharpness %.2f", sharpness))
        UserDefaults.standard.set(sharpness, forKey: "sharpness")
        onSettingsChanged?()
    }
    func setCompare(_ on: Bool) {
        if rejectProbeSetting("compare") { return }
        compare = on
        print("render: split-screen compare \(on ? "on" : "off")")
        onSettingsChanged?()
    }
    var isRecording: Bool { recorder?.isRecording ?? false }
    func toggleRecording() {
        if rejectProbeSetting("recording") { return }
        guard let recorder else { print("record: unavailable"); return }
        if recorder.isRecording { recorder.end() }
        else if let out = outputTexture { recorder.begin(width: out.width, height: out.height) }
        else { print("record: nothing on screen yet") }
        onSettingsChanged?()
    }
    func setEnhancedLook(_ on: Bool) {
        if rejectProbeSetting("enhanced look") { return }
        enhanceLook = on
        UserDefaults.standard.set(on, forKey: "enhancedLook")
        print("render: enhanced look \(on ? "on" : "off")")
        onSettingsChanged?()
    }
    func setAIGrade(_ on: Bool) {
        if rejectProbeSetting("AI grade") { return }
        aiGrade = on
        UserDefaults.standard.set(on, forKey: "aiGrade")
        grade?.reset()
        print("render: AI grade \(on ? "on" : "off")" + (on && grade == nil ? " (unavailable)" : ""))
        onSettingsChanged?()
    }
    func setAIGradeStrength(_ s: Float) {
        if rejectProbeSetting("AI grade strength") { return }
        aiGradeStrength = min(max(s, 0), 1.5)
        UserDefaults.standard.set(aiGradeStrength, forKey: "aiGradeStrength")
        onSettingsChanged?()
    }
    func setHighlightBoost(_ on: Bool) {
        if rejectProbeSetting("highlight boost") { return }
        highlightBoost = on
        print("render: highlight boost \(on ? "on" : "off")")
        onSettingsChanged?()
    }

    override func keyDown(with event: NSEvent) {
        if event.isARepeat { return }
        let cmd = event.modifierFlags.contains(.command)
        switch event.charactersIgnoringModifiers {
        case "u" where !cmd:
            let all = Upscale.allCases
            setUpscale(all[(all.firstIndex(of: upscale)! + 1) % all.count])
        case "i" where !cmd: setInterpolation(interpolationMode.next)
        case "e" where !cmd:
            let all = Power.allCases
            setPower(all[(all.firstIndex(of: powerChoice)! + 1) % all.count])
        case "d" where !cmd: setCleanup(!cleanup)
        case "k" where !cmd: setSharpness(sharpness > 0 ? 0 : 0.5)
        case "v" where !cmd: armFrameDump()
        case "h" where !cmd: setHighlightBoost(!highlightBoost)
        case "s" where !cmd: onToggleSettings?()
        case "c" where !cmd: setCompare(!compare)
        case "l" where !cmd: setEnhancedLook(!enhanceLook)
        case "g" where !cmd: setAIGrade(!aiGrade)
        case "r" where !cmd: toggleRecording()
        case "q" where cmd: NSApp.terminate(nil)
        default: onKey?(event.keyCode, true)
        }
    }

    override func keyUp(with event: NSEvent) { onKey?(event.keyCode, false) }
    /// Decoder/FEC discontinuity: clear interpolation and cadence comparison history without
    /// rebuilding the VT model or resetting generation mode. The next real frame seeds fresh
    /// endpoints and a clean IDR comparison baseline.
    func noteDecoderDiscontinuity(_ reason: String) {
        guard interpolationMode != .off else { return }
        cadence.resetReference()
        interpolator?.noteDiscontinuity(reason)
    }
    func submit(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval = CACurrentMediaTime()) {
        // Stage 0: one-shot decoded-plane dump, armed by V or --dump-frame.
        FrameDump.captureIfArmed(pixelBuffer)
        if lastSourceDecodeAt > 0, decodeAt - lastSourceDecodeAt > 0.1 {
            noteDecoderDiscontinuity("source gap \(Int((decodeAt - lastSourceDecodeAt) * 1000)) ms")
        }
        lastSourceDecodeAt = decodeAt
        if presentProbe == .direct {
            enqueueDirect(pixelBuffer, decodeAt: decodeAt)
            return
        }
        let generating = interpolating
        if generating != wasInterpolating {
            wasInterpolating = generating
            interpolator?.reset()
            cadence.reset()  // don't blend with a frame from before the pause
            lock.lock()
            nativeCooldownBeats = 0
            nativeDrainState = NativeDrainPolicy.State()
            lock.unlock()
        }
        // Native playback is a straight passthrough: no picture comparator, no interpolation
        // mailbox and no CPU pixel work on the decode path.
        guard generating, let ip = ensureInterpolator() else {
            enqueue(pixelBuffer, decodeAt: decodeAt, cadenceAt: decodeAt)
            return
        }
        let repeatFrame = cadence.observe(pixelBuffer)
        let stillScene = cadence.stillScene
        let cadenceAt = CACurrentMediaTime()
        // Explicit mode is authoritative. The comparator only classifies duplicates and static
        // pictures; it never turns generation on or off.
        ip.push(pixelBuffer, repeatFrame: repeatFrame, stillScene: stillScene,
                mode: interpolationMode, generate: true,
                emit: { [weak self] pb, generated in
                    self?.enqueue(pb, decodeAt: decodeAt, cadenceAt: cadenceAt, generated: generated)
                })
    }

    private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval, cadenceAt: CFTimeInterval, generated: Bool = false) {
        let now = CACurrentMediaTime()
        lock.lock()
        lastWatchdogDecodeAt = decodeAt
        lastWatchdogEmitAt = now
        if frameGapSince > 0 {
            let gap = (now - frameGapSince) * 1000
            if gap <= 200 {  // a network/FEC stall is not a display-scheduling gap
                emitGapSamples.append(gap)
                if emitGapSamples.count > 240 { emitGapSamples.removeFirst() }
            }
            if gap > 25 {
                maxFrameGapMs = max(maxFrameGapMs, gap)
                frameGapSamples += 1
                if frameGapSamples % 60 == 1 {
                    let age = (Date().timeIntervalSince1970 - Input.lastInputAt) * 1000
                    print(String(format: "render: emit gap %.1f ms (max %.1f), input age %.0f ms, queue %d/%d, interp %d, generated %@",
                                 gap, maxFrameGapMs, age, pending.count, queueLimit, interpolator?.inFlightCount ?? 0,
                                 generated ? "yes" : "no"))
                }
            }
        }
        frameGapSince = now
        if !generated {
            realAgeSamples.append((now - decodeAt) * 1000)
            if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
        }
        pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, cadenceAt: cadenceAt,
                                   generated: generated, emittedAt: now))
        // Frame generation delivers a pair (generated, real). When the display is late, drop the
        // optional in-between before a real picture: dropping the real frame is what made the
        // cadence stutter and the picture jump.
        let limit = queueLimit
        while pending.count > limit {
            if let i = pending.firstIndex(where: { $0.generated }) {
                pending.remove(at: i)
                droppedGenerated += 1
            } else {
                pending.removeFirst()
                droppedReal += 1
            }
            dropped += 1
        }
        queuePeak = max(queuePeak, pending.count)
        received += 1
        lock.unlock()
    }

    /// Independent 1 Hz stall report on a dispatch queue, not the UI run loop.
    private func heartbeatTick() {
        let now = CACurrentMediaTime()
        lock.lock()
        let decode = lastWatchdogDecodeAt
        let emit = lastWatchdogEmitAt
        let pendingCount = pending.count
        let ticksNow = ticks
        let takenNow = taken
        let committed = cbCommitted
        let completed = cbCompleted
        let statusErrors = cbStatusErrors
        let presents = presCallbacks
        let fallbacks = presTimeZeroFallbacks
        let noPending = skipNoPending
        let throttled = skipThrottle
        let failureCounts = [failDescribe, failTexture, failPrepare, failCommandBuffer, failEncoder]
        let lastRecord = lastStats
        let visible = viewVisible
        let skippedHidden = skippedInvisible
        let generator = interpolator?.telemetry ?? "off"
        let genOverwritten = droppedGenerated
        lock.unlock()

        let decodeAge = decode > 0 ? now - decode : 0
        let emitAge = emit > 0 ? now - emit : 0
        let recordAge = now - lastRecord
        let inFlight = interpolator?.inFlightCount ?? 0
        let line = String(format:
            "heartbeat: record age %.1f s, decode age %.1f s, emit age %.1f s, link ticks %d, taken %d, pending %d, visible %@, hidden-skip %d, vt %d, gen %@, gen-overwrite %d, cb c/e/x %d/%d/%d, present cb/fb %d/%d, throttle/pending %d/%d, fail d/t/p/c/e %d/%d/%d/%d/%d",
            recordAge, decodeAge, emitAge, ticksNow, takenNow, pendingCount,
            visible ? "yes" : "no", skippedHidden, inFlight, generator, genOverwritten,
            committed, completed, statusErrors, presents, fallbacks, throttled, noPending,
            failureCounts[0], failureCounts[1], failureCounts[2], failureCounts[3], failureCounts[4])
        try? line.write(toFile: "/tmp/ps5stream.heartbeat", atomically: true, encoding: .utf8)
        if recordAge > 1.5 || decodeAge > 0.5 || emitAge > 0.5 || statusErrors > 0 {
            print(line)
        }
    }

    /// Direct probe: the decoder thread never waits and never touches Metal. It keeps only the
    /// newest decoded frame and wakes the dedicated serial render queue.
    private func enqueueDirect(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval) {
        lock.lock()
        if lastDirectDecodeAt > 0 {
            let gap = (decodeAt - lastDirectDecodeAt) * 1000
            if directSourceGapSamples.count >= Self.percentileCapacity { directSourceGapSamples.removeFirst() }
            directSourceGapSamples.append(gap)
        }
        lastDirectDecodeAt = decodeAt
        if directFrame != nil { dropped += 1 }
        directFrame = QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt,
                                  cadenceAt: 0, generated: false)
        queuePeak = max(queuePeak, 1)
        received += 1
        lock.unlock()
        directWake.signal()
    }

    // MARK: - Frame description

    private struct FrameInfo {
        var lumaFormat: MTLPixelFormat
        var chromaFormat: MTLPixelFormat
        var uniforms: Uniforms
        var hdr: Bool
        var bits: Int
    }

    private func describe(_ pb: CVPixelBuffer) -> FrameInfo? {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let bits: Int, full: Bool
        switch fmt {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: (bits, full) = (8, false)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: (bits, full) = (8, true)
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: (bits, full) = (10, false)
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: (bits, full) = (10, true)
        default: return nil
        }
        func attachment(_ key: CFString) -> String? {
            CVBufferCopyAttachment(pb, key, nil) as? String
        }
        let transfer = attachment(kCVImageBufferTransferFunctionKey)
        let matrix = attachment(kCVImageBufferYCbCrMatrixKey)
        // H.264/HEVC 4:2:0 is left-sited by default. The shader's taps assume centred
        // siting, so a left-sited buffer needs a quarter-texel shift.
        let siting = attachment(kCVImageBufferChromaLocationTopFieldKey)
        let chromaShift: Float = siting == (kCVImageBufferChromaLocation_Left as String) ? 0.25 : 0
        let hdr = transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        let is2020 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) || (matrix == nil && hdr)
        let is601 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
        let (kr, kb): (Float, Float) = is2020 ? (0.2627, 0.0593) : is601 ? (0.299, 0.114) : (0.2126, 0.0722)
        let kg = 1 - kr - kb

        let maxV = Float((1 << bits) - 1), unit = Float(1 << (bits - 8))
        let yOff = full ? 0 : 16 * unit / maxV
        let cOff = 128 * unit / maxV
        let sy = full ? 1 : maxV / (219 * unit)
        let sc = full ? 1 : maxV / (224 * unit)
        let m = simd_float3x3(columns: (
            simd_float3(sy, sy, sy),
            simd_float3(0, -2 * (1 - kb) * kb / kg, 2 * (1 - kb)) * sc,
            simd_float3(2 * (1 - kr), -2 * (1 - kr) * kr / kg, 0) * sc))
        return FrameInfo(
            lumaFormat: bits == 8 ? .r8Unorm : .r16Unorm,
            chromaFormat: bits == 8 ? .rg8Unorm : .rg16Unorm,
            uniforms: Uniforms(m: m, offset: simd_float3(yOff, cOff, cOff),
                               chroma: simd_float4(Float(chromaFilter.shaderIndex), chromaShift, 0, 0)),
            hdr: hdr, bits: bits)
    }

    private func configureLayer(hdr: Bool) {
        streamHDR = hdr
        guard layerIsHDR != hdr else { return }
        layerIsHDR = hdr
        let colorSpace = hdr ? CGColorSpace(name: CGColorSpace.itur_2100_PQ)
                             : CGColorSpace(name: CGColorSpace.sRGB)
        let edr: CAEDRMetadata? = hdr
            ? CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000, opticalOutputScale: 203)
            : nil
        // CAMetalLayer is an AppKit layer: set its properties on the main thread, never on the
        // render queue.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.metalLayer.wantsExtendedDynamicRangeContent = hdr
            self.metalLayer.colorspace = colorSpace
            self.metalLayer.edrMetadata = edr
        }
    }

    // MARK: - Sizing

    /// The picture target, not the drawable. Native keeps the stream's resolution (1080p on a PS5);
    /// 1440/2160 are explicit content resolutions. The final present pass letterboxes this into the
    /// layer, so the drawable can be a different size.
    private func targetSize(srcW: Int, srcH: Int) -> (Int, Int) {
        if outputHeight == 0 { return (srcW, srcH) }
        let h = max(2, outputHeight & ~1)
        return (max(2, h * srcW / srcH & ~1), h)
    }

    /// Physical pixels of the layer, including the bars around a 16:9 stream.
    private func layerPixelSize() -> (Int, Int) {
        lock.lock()
        let size = cachedLayerSize
        lock.unlock()
        return size
    }

    private func makeTexture(_ w: Int, _ h: Int) -> MTLTexture? {
        let td = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead, .shaderWrite]
        td.storageMode = .private
        return device.makeTexture(descriptor: td)
    }

    /// The 16:9 picture area inside the drawable, in physical pixels.
    private func fittedContentSize(_ w: Int, _ h: Int, in drawable: CAMetalDrawable) -> (Int, Int) {
        let dw = Double(drawable.texture.width), dh = Double(drawable.texture.height)
        let s = min(dw / Double(w), dh / Double(h))
        // Round, do not truncate: 1920 × 2.14 can land at 4111.999…, which truncates to 4111 and
        // then to 4110 after & ~1 — two pixels short of the drawable, forcing the present pass into
        // a second resample.
        let cw = min(drawable.texture.width, Int((Double(w) * s).rounded()) & ~1)
        let ch = min(drawable.texture.height, Int((Double(h) * s).rounded()) & ~1)
        return (max(2, cw), max(2, ch))
    }

    /// Final pass into the drawable. A render pass, not a blit, is legal with framebufferOnly
    /// and is the direct-to-display path: clear the bars, then draw the 16:9 texture centred.
    private func encodePresent(_ cb: MTLCommandBuffer, source: MTLTexture,
                               drawable: CAMetalDrawable, traceBase: UInt64?,
                               exact1to1: Bool = false) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        let dw = Double(drawable.texture.width), dh = Double(drawable.texture.height)
        let sw = Double(source.width), sh = Double(source.height)
        // Whole-pixel viewport. exact1to1 is used for the native Lanczos texture: its size is
        // already the fitted picture area, so re-deriving a scale factor would add a second
        // resample (and a 4110 → 4112 stretch at that).
        let vw: Double
        let vh: Double
        if exact1to1 {
            vw = sw
            vh = sh
        } else {
            let s = min(dw / sw, dh / sh)
            vw = (sw * s).rounded(.down)
            vh = (sh * s).rounded(.down)
        }
        let ox = ((dw - vw) * 0.5).rounded(.down)
        let oy = ((dh - vh) * 0.5).rounded(.down)
        enc.setViewport(MTLViewport(originX: ox, originY: oy,
                                    width: vw, height: vh, znear: 0, zfar: 1))
        enc.setRenderPipelineState(presentPipeline)
        enc.setFragmentTexture(source, index: 0)
        var debandStrength: Float = deband ? 1.0 / 255.0 : 0
        enc.setFragmentBytes(&debandStrength, length: MemoryLayout<Float>.size, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        signalTrace(cb, base: traceBase, offset: 4)
    }

    private func prepare(srcW: Int, srcH: Int, outW: Int, outH: Int) {
        // Layer geometry is published by cacheGeometry() on the main thread; this queue only
        // reads cached values and never touches AppKit or CAMetalLayer properties.
        if rgbTexture?.width != srcW || rgbTexture?.height != srcH {
            rgbTexture = makeTexture(srcW, srcH)
            outputTexture = nil
        }
        let sizeMatches = outputTexture?.width == outW && outputTexture?.height == outH
        let modeMatches = scalerHDR == layerIsHDR
        if sizeMatches, modeMatches { return }
        if !sizeMatches {
            outputTexture = makeTexture(outW, outH)
        }

        scaler = nil
        scalerHDR = nil
        if useMetalFX, outW > srcW || outH > srcH {
            let d = MTLFXSpatialScalerDescriptor()
            d.inputWidth = srcW
            d.inputHeight = srcH
            d.outputWidth = outW
            d.outputHeight = outH
            d.colorTextureFormat = .rgba16Float
            d.outputTextureFormat = .rgba16Float
            // SDR is gamma-encoded 0...1 (perceptual); HDR is PQ-encoded and needs MetalFX's
            // tone-mapping-aware path, otherwise it is treated as if it were sRGB.
            d.colorProcessingMode = (layerIsHDR == true) ? .hdr : .perceptual
            scaler = d.makeSpatialScaler(device: device)
            scalerHDR = layerIsHDR
        }
    }

    // MARK: - Drawing

    private var loggedDisplay = false
    private var lastPresentAt: CFTimeInterval = 0
    /// Beats still to skip in native playback after a present; reset whenever the mode changes.
    private var nativeCooldownBeats = 0
    /// Backlog streaks (limit edge and stuck one-frame) that drive the drain rule.
    private var nativeDrainState = NativeDrainPolicy.State()
    /// Diagnostics for --verbose: display-link ticks, frames taken, drawables refused.
    private(set) var ticks = 0, taken = 0, noDrawable = 0
    /// Register the four GPU boundaries for one frame. Host notification times are relative
    /// markers, not GPU clock timestamps; they are only used in --trace-latency mode.
    private func beginTrace(_ cb: MTLCommandBuffer, _ trace: FrameTrace) -> UInt64? {
        if traceEvent == nil {
            traceEvent = device.makeSharedEvent()
            traceListener = MTLSharedEventListener(dispatchQueue: DispatchQueue(
                label: "ps5stream.gpu-trace", qos: .userInteractive))
        }
        guard let event = traceEvent, let listener = traceListener else { return nil }
        let base = traceSignalValue
        traceSignalValue += 5
        let stages: [(UInt64, FrameTrace.GPUStage)] = [
            (0, .start), (1, .neural), (2, .lanczos), (3, .post), (4, .blit),
        ]
        for (offset, stage) in stages {
            event.notify(listener, atValue: base + offset) { [weak trace] _, _ in
                guard let trace else { return }
                self.telemetryQueue.async { trace.gpu[stage] = CACurrentMediaTime() }
            }
        }
        cb.encodeSignalEvent(event, value: base)
        return base
    }

    private func signalTrace(_ cb: MTLCommandBuffer, base: UInt64?, offset: UInt64) {
        guard let base, let event = traceEvent else { return }
        cb.encodeSignalEvent(event, value: base + offset)
    }

    private func traceLine(_ traces: [FrameTrace]) -> String {
        var decodeCadence: [Double] = [], cadenceTick: [Double] = [], tickDrawable: [Double] = []
        var drawableSubmit: [Double] = [], submitGPU: [Double] = [], submitPresent: [Double] = []
        var decodePresent: [Double] = [], neural: [Double] = [], lanczos: [Double] = []
        var post: [Double] = [], blit: [Double] = []
        var targetLead: [Double] = [], presentLag: [Double] = []
        for t in traces {
            if t.cadenceAt > 0 { decodeCadence.append((t.cadenceAt - t.decodeAt) * 1000) }
            if t.tickAt > 0 { cadenceTick.append((t.tickAt - t.cadenceAt) * 1000) }
            if t.drawableAt > 0 { tickDrawable.append((t.drawableAt - t.tickAt) * 1000) }
            if t.submitAt > 0 { drawableSubmit.append((t.submitAt - t.drawableAt) * 1000) }
            if t.gpuDoneAt > 0 { submitGPU.append((t.gpuDoneAt - t.submitAt) * 1000) }
            if t.targetAt > 0, t.tickAt > 0 {
                targetLead.append((t.targetAt - t.tickAt) * 1000)
            }
            if t.presentedAt > 0 {
                submitPresent.append((t.presentedAt - t.submitAt) * 1000)
                decodePresent.append((t.presentedAt - t.decodeAt) * 1000)
                if t.targetAt > 0 { presentLag.append((t.presentedAt - t.targetAt) * 1000) }
            }
            if let start = t.gpu[.start], let end = t.gpu[.neural] { neural.append((end - start) * 1000) }
            if let start = t.gpu[.neural], let end = t.gpu[.lanczos] { lanczos.append((end - start) * 1000) }
            if let start = t.gpu[.lanczos], let end = t.gpu[.post] { post.append((end - start) * 1000) }
            if let start = t.gpu[.post], let end = t.gpu[.blit] { blit.append((end - start) * 1000) }
        }
        var parts: [String] = []
        func add(_ name: String, _ values: [Double]) {
            guard !values.isEmpty else { return }
            let sorted = values.sorted()
            let p50 = sorted[sorted.count / 2]
            let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
            parts.append(String(format: "%@ %.2f/%.2f", name, p50, p95))
        }
        add("dec-cad", decodeCadence)
        add("cad-tick", cadenceTick)
        add("tick-draw", tickDrawable)
        add("draw-cb", drawableSubmit)
        add("cb-gpu", submitGPU)
        add("sub-pres", submitPresent)
        add("dec-pres", decodePresent)
        add("target-lead", targetLead)
        add("pres-lag", presentLag)
        add("fsrcnnx", neural)
        add("lanczos", lanczos)
        add("post", post)
        add("blit", blit)
        return parts.joined(separator: " ")
    }



    /// The one render body used by both the display link and the temporary direct-present probe.
    /// Returns false when the frame was not committed, so the caller can keep it for another try.
    private func renderFrame(frame: QueuedFrame, drawable: CAMetalDrawable,
                             tickAt: CFTimeInterval, targetAt: CFTimeInterval) -> Bool {
        let pb = frame.buffer
        let submittedAt = frame.submittedAt
        let collectTrace = traceLatency || presentProbe == .direct
        let trace = collectTrace ? FrameTrace(
            decodeAt: frame.decodeAt, cadenceAt: frame.cadenceAt, tickAt: tickAt,
            targetAt: targetAt, generated: frame.generated) : nil
        trace?.emittedAt = frame.emittedAt
        lock.lock()
        taken += 1
        lock.unlock()
        guard let info = describe(pb) else {
            if !warnedFormat {
                warnedFormat = true
                print("render: unsupported pixel format \(CVPixelBufferGetPixelFormatType(pb))")
            }
            return false
        }

        let srcW = CVPixelBufferGetWidth(pb), srcH = CVPixelBufferGetHeight(pb)
        var lumaRef: CVMetalTexture?, chromaRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, pb, nil, info.lumaFormat, srcW, srcH, 0, &lumaRef)
        CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, pb, nil, info.chromaFormat, srcW / 2, srcH / 2, 1, &chromaRef)
        guard let lumaRef, let chromaRef,
              let decodedLuma = CVMetalTextureGetTexture(lumaRef),
              let decodedChroma = CVMetalTextureGetTexture(chromaRef)
        else { return false }
        var luma = decodedLuma, chroma = decodedChroma

        configureLayer(hdr: info.hdr)
        let (outW, outH) = targetSize(srcW: srcW, srcH: srcH)
        sourceSize = (srcW, srcH)
        contentSize = (outW, outH)
        prepare(srcW: srcW, srcH: srcH, outW: outW, outH: outH)
        guard let rgb = rgbTexture, let outTexture = outputTexture else { return false }
        var out = outTexture
        guard let cb = queue.makeCommandBuffer() else {
            lock.lock()
            noDrawable += 1
            lock.unlock()
            return false
        }
        trace?.drawableAt = CACurrentMediaTime()
        let traceBase = trace.flatMap { beginTrace(cb, $0) }

        // Neural path: FSRCNNX doubles the luma, Lanczos fits that single channel to the window, then the
        // colour conversion (and highlight boost) runs once, straight into the output at window size.
        // Only used when the window is bigger than the source.
        // Clean-up runs first, on the decoded planes, so neither the network nor MetalFX sharpens the steps.
        let cleaning = cleanup && !info.hdr && cleaner != nil
        if cleaning, let (l, c) = cleaner?.encode(cb, luma: luma, chroma: chroma, bits: info.bits) { (luma, chroma) = (l, c) }
        let direct = outW == srcW && outH == srcH
        var lumaIn = luma, target = direct ? out : rgb, neural = false
        // Both the real and the generated frames go through the same network. Mixing HQ on real
        // frames with the fast network on in-betweens made the picture alternate between sharp and
        // soft at 60 fps. In-betweens are full 1080p now, so there is no resolution switch either.
        let useHQ = upscale == .neuralHQ && power >= .balanced
        let net = useHQ ? neuralHQ : upscale == .neuralHQ || upscale == .neuralFast ? neuralFast : nil
        // FSRCNNX is a 2x network. Running it for 1440p would render 4K and immediately downsample
        // it: slower and softer than one direct 1080p→1440p scale. Only use it when the target is at
        // least 2x in both axes.
        let neuralFits = outW >= srcW * 2 && outH >= srcH * 2
        if let net, neuralFits, let luma2x = net.encode(cb, luma: luma) {
            if lumaOutTexture?.width != outW || lumaOutTexture?.height != outH {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: outW, height: outH, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite]
                d.storageMode = .private
                lumaOutTexture = device.makeTexture(descriptor: d)
            }
            if let lumaOut = lumaOutTexture {
                if luma2x.width == outW, luma2x.height == outH {
                    lumaIn = luma2x
                } else {
                    // FSRCNNX is 2x. Lanczos fits it once to the chosen output: no extra resample
                    // when the target is exactly 4K (3840×2160).
                    lanczos.encode(commandBuffer: cb, sourceTexture: luma2x, destinationTexture: lumaOut)
                    lumaIn = lumaOut
                }
                target = out; neural = true
            }
        }

        // Mark the end of pre-scale work even when the network was skipped, so a skipped event
        // cannot make the following stage absorb the neural time.
        signalTrace(cb, base: traceBase, offset: 1)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var uniforms = info.uniforms
        // Only boost when there's real headroom between the source peak and the panel.
        let srcPeak = Float(min(max(sourcePeakNits, 300), 800))
        let boosting = info.hdr && highlightBoost
        if boosting { uniforms.boost = simd_float4(boostKnee, srcPeak, boostTarget, 1) }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(lumaIn, index: 0)
        enc.setFragmentTexture(chroma, index: 1)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()

        let fx = useMetalFX && !neural ? scaler : nil
        if neural || direct {
            // already rendered into `out`
        } else if let fx {
            fx.colorTexture = rgb
            fx.outputTexture = out
            fx.encode(commandBuffer: cb)
        } else if useMetalFX {
            bilinear.encode(commandBuffer: cb, sourceTexture: rgb, destinationTexture: out)
        } else {
            // A single Lanczos pass is the correct 1080p→1440p filter; it is also the fallback for
            // downscaling and for a 2x target that is not exactly FSRCNNX's output.
            lanczos.encode(commandBuffer: cb, sourceTexture: rgb, destinationTexture: out)
        }
        signalTrace(cb, base: traceBase, offset: 2)
        // Sharpen last, after the scaler and before the grades, so the detail it recovers survives.
        // Ping-pong: read the scaler output, write a separate texture.
        if sharpness > 0, let ce = cb.makeComputeCommandEncoder() {
            if sharpenTexture?.width != outW || sharpenTexture?.height != outH {
                sharpenTexture = makeTexture(outW, outH)
            }
            if let sharp = sharpenTexture {
                var s = sharpness
                ce.setComputePipelineState(casPipeline)
                ce.setTexture(out, index: 0)
                ce.setTexture(sharp, index: 1)
                ce.setBytes(&s, length: 4, index: 0)
                ce.dispatchThreads(MTLSize(width: outW, height: outH, depth: 1),
                                   threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                ce.endEncoding()
                out = sharp
            } else {
                ce.endEncoding()
            }
        }
        // Grade after scaling (so the upscaler sees the original picture) and before the compare split
        // (so its left half stays standard).
        let aiGrading = aiGrade && grade != nil
        if aiGrading, let grade {
            grade.strength = aiGradeStrength
            grade.encode(cb, frame: out, hdr: info.hdr)
        }
        let grading = enhanceLook && look != nil
        if grading { look?.encode(cb, frame: out, hdr: info.hdr) }
        if compare {
            if compareTexture?.width != outW || compareTexture?.height != outH { compareTexture = makeTexture(outW, outH) }
            if let cmp = compareTexture, let e2 = cb.makeRenderCommandEncoder(descriptor: {
                let d = MTLRenderPassDescriptor()
                d.colorAttachments[0].texture = rgb
                d.colorAttachments[0].loadAction = .dontCare
                d.colorAttachments[0].storeAction = .store
                return d
            }()) {
                var plain = info.uniforms  // no highlight boost
                e2.setRenderPipelineState(pipeline)
                e2.setFragmentTexture(decodedLuma, index: 0)
                e2.setFragmentTexture(decodedChroma, index: 1)
                e2.setFragmentBytes(&plain, length: MemoryLayout<Uniforms>.stride, index: 0)
                e2.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e2.endEncoding()
                bilinear.encode(commandBuffer: cb, sourceTexture: rgb, destinationTexture: cmp)
                if let ce = cb.makeComputeCommandEncoder() {
                    // Divider at about 200 nits in HDR (PQ 0.58), plain white-ish in SDR.
                    var white = info.hdr ? simd_float4(0.58, 0.58, 0.58, 1) : simd_float4(0.85, 0.85, 0.85, 1)
                    ce.setComputePipelineState(splitCompose)
                    ce.setTexture(cmp, index: 0)
                    ce.setTexture(out, index: 1)
                    ce.setBytes(&white, length: 16, index: 0)
                    ce.dispatchThreads(MTLSize(width: outW / 2 + 2, height: outH, depth: 1),
                                       threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                    ce.endEncoding()
                }
            }
        }

        // Native playback keeps the stream's 1080p content but the drawable is ~2x wider. Scaling
        // once with Lanczos and presenting 1:1 removes the bilinear stretch that made the native
        // picture look softer than the console's own output. HDR keeps the PQ-domain path:
        // resampling PQ-encoded values with a sharp kernel rings.
        var presentSource = out
        var exact1to1 = false
        if outputHeight == 0, !info.hdr {
            let (cw, ch) = fittedContentSize(out.width, out.height, in: drawable)
            if cw > out.width, ch > out.height {
                if presentTexture?.width != cw || presentTexture?.height != ch {
                    presentTexture = makeTexture(cw, ch)
                }
                if let ps = presentTexture {
                    lanczos.encode(commandBuffer: cb, sourceTexture: out, destinationTexture: ps)
                    presentSource = ps
                    exact1to1 = true
                }
            }
        }
        if let recorder, recorder.isRecording { recorder.capture(cb, frame: out, hdr: info.hdr) }
        encodePresent(cb, source: presentSource, drawable: drawable, traceBase: traceBase,
                      exact1to1: exact1to1)
        lock.lock()
        let targetHz = cachedMaxFPS
        lock.unlock()
        let targetFrameMs = 1000.0 / max(1, targetHz)
        let squeezeThresholdMs = targetFrameMs * 0.5
        drawable.addPresentedHandler { [weak self, trace] d in
            let raw = d.presentedTime
            let fallback = raw <= 0
            let at = fallback ? CACurrentMediaTime() : raw
            self?.telemetryQueue.async { [weak self] in
                guard let self, at > 0 else { return }
                self.lock.lock()
                self.presCallbacks += 1
                if fallback { self.presTimeZeroFallbacks += 1 }
                if self.lastPresentSampleAt > 0 {
                    let gap = (at - self.lastPresentSampleAt) * 1000
                    if gap > 0 && gap < 1000 {
                        if self.presentGapSamples.count >= Self.percentileCapacity {
                            self.presentGapSamples.removeFirst()
                        }
                        self.presentGapSamples.append(gap)
                        // At 120 Hz an 8.3 ms gap is the normal beat, not a squeeze.
                        if gap < squeezeThresholdMs { self.squeezedPresents += 1 }
                    }
                }
                self.lastPresentSampleAt = at
                if self.presentProbe == .direct {
                    if self.lastDirectPresentAt > 0 {
                        if self.directDisplayGapSamples.count >= Self.percentileCapacity {
                            self.directDisplayGapSamples.removeFirst()
                        }
                        self.directDisplayGapSamples.append((at - self.lastDirectPresentAt) * 1000)
                    }
                    self.lastDirectPresentAt = at
                }
                self.lock.unlock()
                guard let trace else { return }
                trace.presentedAt = at
                trace.presentedRaw = raw
                trace.presentedFallback = fallback
                self.noteGlobalPresent(trace: trace)
            }
        }
        cb.present(drawable)
        let p = power
        if p != loggedPower {
            loggedPower = p
            print("render: power \(p.name)" + (p != powerChoice ? " (stepped down from \(powerChoice.name): \(powerLimitReason))" : ""))
            DispatchQueue.main.async { [weak self] in self?.onSettingsChanged?() }
        }
        let generating = interpolating
        let netName = upscale == .neuralHQ && p >= .balanced ? "Neural HQ" : "Neural fast"
        let scalerName = neural ? (upscale == .neuralHQ && p >= .balanced ? "Neural HQ" : "Neural fast")
            : direct ? "native" : fx != nil ? "MetalFX" : useMetalFX ? "bilinear" : "Lanczos"
        let interp = generating ? String(format: "frame generation 60→120 (%.1f ms) ", interpolator?.lastMs ?? 0) : ""
        var mode = p.name + " | " + interp + (neural ? netName : scalerName) + (info.hdr ? " HDR" : " SDR")
        mode += cleaning ? " clean" : ""
        mode += (aiGrading ? String(format: " ai-grade %.1f", aiGradeStrength) : "")
        mode += grading ? " look" : ""
        mode += (boosting ? String(format: " boost %.0f->%.0f nits", srcPeak, boostTarget) : "")
        mode += compare ? " | compare" : ""
        mode += isRecording ? " | REC" : ""
        switch presentProbe {
        case .direct:
            mode += " | direct probe"
            if let sync = displaySyncSetting { mode += " sync \(sync ? "on" : "off")" }
        case .link:
            mode += " | link probe"
            if let sync = displaySyncSetting { mode += " sync \(sync ? "on" : "off")" }
        }

        let stats = StatsSnapshot(
            contentResolution: contentResolution,
            gameFPS: cadence.gameFPS,
            interpolating: interpolating,
            vtStats: interpolator?.latencyStats ?? "off",
            interpSkipped: interpolator?.skipped ?? 0,
            isRecording: recorder?.isRecording ?? false)
        cb.addCompletedHandler { [weak self] cb in
            _ = (lumaRef, chromaRef, pb)  // keep the source frame alive until the GPU is done with it
            let gpuStart = cb.gpuStartTime
            let gpuEnd = cb.gpuEndTime
            let callbackAt = CACurrentMediaTime()
            // A completed handler can run after the drawable is already on screen. Use the GPU's
            // host-time end stamp for the trace; the callback time measures CPU wake-up, not render.
            let readyAt = gpuEnd > 0 ? gpuEnd : callbackAt
            let ms = gpuEnd > 0 && gpuStart > 0 ? (gpuEnd - gpuStart) * 1000 : 0
            let latency = (readyAt - submittedAt) * 1000
            if let self {
                lock.lock()
                cbCompleted += 1
                if cb.status != .completed { cbStatusErrors += 1 }
                lock.unlock()
            }
            self?.telemetryQueue.async { [weak self] in
                trace?.gpuStartAt = gpuStart
                trace?.gpuEndAt = gpuEnd
                trace?.gpuDoneAt = readyAt
                trace?.callbackAt = callbackAt
                if let trace { self?.noteGlobalPresent(trace: trace) }
                self?.record(gpuMs: ms, latencyMs: latency, mode: mode,
                             scaler: neural ? netName : scalerName,
                             src: (srcW, srcH), out: (outW, outH), stats: stats, trace: trace)
            }
        }
        lock.lock()
        cbCommitted += 1
        lock.unlock()
        trace?.submitAt = CACurrentMediaTime()
        cb.commit()
        return true
    }

    private func percentilePair(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "—" }
        let sorted = values.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        return String(format: "%.1f/%.1f", p50, p95)
    }

    /// Called on the main thread from both the drawable-presented and command-completion paths.
    /// A trace is counted once, and only when the drawable reported a real presented timestamp.
    private func noteGlobalPresent(trace: FrameTrace) {
        guard !trace.didRecordGlobalPresent, trace.presentedAt > 0 else { return }
        trace.didRecordGlobalPresent = true
        lock.lock()
        globalPresentTotal += 1
        if trace.presentedFallback {
            globalPresentFallbacks += 1
        } else {
            addGlobalDecPresent((trace.presentedAt - trace.decodeAt) * 1000)
        }
        lock.unlock()
    }

    /// Called under `lock`; the ring is bounded so a long A/B run stays flat in memory.
    private func addGlobalDecPresent(_ value: Double) {
        guard value.isFinite, value > 0 else { return }
        globalDecPresent[globalDecPresentIndex] = value
        globalDecPresentIndex = (globalDecPresentIndex + 1) % Self.percentileCapacity
        globalDecPresentCount = min(globalDecPresentCount + 1, Self.percentileCapacity)
    }

    /// Called under `lock`.
    private func globalDecPresentPercentiles() -> (p50: Double, p95: Double, count: Int)? {
        guard globalDecPresentCount > 0 else { return nil }
        let start = (globalDecPresentIndex - globalDecPresentCount + Self.percentileCapacity) % Self.percentileCapacity
        var values: [Double] = []
        values.reserveCapacity(globalDecPresentCount)
        for i in 0..<globalDecPresentCount {
            values.append(globalDecPresent[(start + i) % Self.percentileCapacity])
        }
        values.sort()
        return (values[values.count / 2],
                values[min(values.count - 1, Int(Double(values.count) * 0.95))],
                values.count)
    }

    private func printProbeSummary() {
        let label: String
        switch presentProbe {
        case .direct:
            label = displaySyncSetting.map { "direct sync \($0 ? "on" : "off")" } ?? "direct"
        case .link:
            label = displaySyncSetting.map { "link sync \($0 ? "on" : "off")" } ?? "link"
        }
        lock.lock()
        let summary = globalDecPresentPercentiles()
        let total = globalPresentTotal
        let fallback = globalPresentFallbacks
        lock.unlock()
        if let summary {
            print(String(format: "probe: exit %@ global raw dec-pres p50 %.2f ms p95 %.2f ms (n=%d, total=%d, fallback=%d)",
                         label, summary.p50, summary.p95, summary.count, total, fallback))
        } else {
            print(String(format: "probe: exit %@ global raw dec-pres unavailable (total=%d, fallback=%d)",
                         label, total, fallback))
        }
    }

    private func record(gpuMs: Double, latencyMs: Double, mode: String, scaler: String, src: (Int, Int), out: (Int, Int), stats: StatsSnapshot, trace: FrameTrace? = nil) {
        presented += 1
        gpuMsSum += gpuMs
        latencySamples.append(latencyMs)
        if let trace {
            noteGlobalPresent(trace: trace)
            traceSamples.append(trace)
            if presentProbe == .direct, trace.emittedAt > 0 {
                lock.lock()
                let decEmit = (trace.emittedAt - trace.decodeAt) * 1000
                if directDecodeEmitSamples.count >= Self.percentileCapacity { directDecodeEmitSamples.removeFirst() }
                directDecodeEmitSamples.append(decEmit)
                if trace.presentedAt > 0 {
                    let emitDisplay = (trace.presentedAt - trace.emittedAt) * 1000
                    if directEmitDisplaySamples.count >= Self.percentileCapacity { directEmitDisplaySamples.removeFirst() }
                    directEmitDisplaySamples.append(emitDisplay)
                }
                lock.unlock()
            }
            let decPres = trace.presentedAt > 0 ? (trace.presentedAt - trace.decodeAt) * 1000 : Double.nan
            let suspicious = trace.presentedAt > 0 &&
                (decPres < 12 || trace.presentedAt < trace.gpuDoneAt)
            if traceLatency, suspicious, traceAnomalies < 20 {
                traceAnomalies += 1
                print(String(format:
                    "trace anomaly #%d fallback=%@ dec-pres=%.2f cb-gpu=%.2f sub-pres=%.2f pres-gpu=%.2f callback-gpu=%.2f raw=%.6f pres=%.6f gpuEnd=%.6f callback=%.6f",
                    traceAnomalies, trace.presentedFallback ? "yes" : "no",
                    decPres, (trace.gpuDoneAt - trace.submitAt) * 1000,
                    (trace.presentedAt - trace.submitAt) * 1000,
                    (trace.presentedAt - trace.gpuDoneAt) * 1000,
                    (trace.callbackAt - trace.gpuDoneAt) * 1000,
                    trace.presentedRaw, trace.presentedAt, trace.gpuEndAt, trace.callbackAt))
            }
        }
        let now = CACurrentMediaTime()
        let dt = now - lastStats
        guard dt >= 1 else { return }
        // Once per second, never from renderFrame(): takeInterval() sorts its window and clears
        // every counter, so calling it per frame erased the network and decode telemetry.
        let extra = extraStats?(dt) ?? ""
        let clock = String(Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()))
        var globalStats = ""
        var directStats = ""
        lock.lock()
        let got = received, skipped = dropped, peak = queuePeak
        let emitGap = percentilePair(emitGapSamples)
        let realAge = percentilePair(realAgeSamples)
        let presentGap = percentilePair(presentGapSamples)
        let squeezed = squeezedPresents
        received = 0
        dropped = 0
        droppedGenerated = 0
        droppedReal = 0

        emitGapSamples.removeAll(keepingCapacity: true)
        realAgeSamples.removeAll(keepingCapacity: true)
        presentGapSamples.removeAll(keepingCapacity: true)
        squeezedPresents = 0
        queuePeak = presentProbe == .direct ? (directFrame == nil ? 0 : 1) : pending.count
        let sorted = latencySamples.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        if let g = globalDecPresentPercentiles() {
            globalStats = String(format:
                " | global raw dec-pres p50/p95 %.1f/%.1f ms (n=%d, total=%d, fallback=%d)",
                g.p50, g.p95, g.count, globalPresentTotal, globalPresentFallbacks)
        }
        if presentProbe == .direct {
            directStats = String(format:
                " | direct src-dec %@ dec-emit %@ emit-disp %@ disp-gap %@",
                percentilePair(directSourceGapSamples), percentilePair(directDecodeEmitSamples),
                percentilePair(directEmitDisplaySamples), percentilePair(directDisplayGapSamples))
            directSourceGapSamples.removeAll(keepingCapacity: true)
            directDecodeEmitSamples.removeAll(keepingCapacity: true)
            directEmitDisplaySamples.removeAll(keepingCapacity: true)
            directDisplayGapSamples.removeAll(keepingCapacity: true)
        }
        lock.unlock()
        let gameRateNote = stats.gameFPS > 0 ? " game \(stats.gameFPS) fps," : ""
        var line = clock + " " + stats.contentResolution + " | " + String(
            format: "%@ | %dx%d -> %dx%d |\(gameRateNote) in %.0f fps, shown %.0f fps, skipped %d | GPU %.2f ms | latency p50 %.0f ms p95 %.0f ms | queue peak %d",
            mode, src.0, src.1, out.0, out.1,
            Double(got) / dt, Double(presented) / dt, skipped, gpuMsSum / Double(presented), p50, p95, peak)
        if stats.interpolating {
            line += String(format: " | pair arrival gap %@ ms, real age %@ ms, drop g/r %d/%d",
                           emitGap, realAge, droppedGenerated, droppedReal)
        }
        // Present-to-present spacing is the picture's own cadence and matters in native mode too.
        line += String(format: " | present gap %@ ms, squeeze %d",
                       presentGap, squeezed)
        if stats.interpolating {
            line += String(format: " | vt %@", stats.vtStats)
        }
        if stats.interpSkipped > 0 { line += " | interp skip \(stats.interpSkipped)" }
        if !globalStats.isEmpty { line += globalStats }
        if !directStats.isEmpty { line += directStats }
        if traceLatency, !traceSamples.isEmpty { line += " | " + traceLine(traceSamples) }
        if !extra.isEmpty { line += " | " + extra }
        if let gen = interpolator?.takeGenerationTelemetry() { line += " | \(gen.line)" }
        lock.lock()
        let noPendingNow = skipNoPending
        let throttleNow = skipThrottle
        lock.unlock()
        line += String(format: " | no_pend %d, throttle %d",
                       noPendingNow - lastNoPendingSample, throttleNow - lastThrottleSample)
        lastNoPendingSample = noPendingNow
        lastThrottleSample = throttleNow
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.activeScaler = scaler
            self.window?.title = line
            self.onSettingsChanged?()
        }
        if stats.isRecording { recorder?.note(line) }
        print(line)
        presented = 0
        gpuMsSum = 0
        latencySamples.removeAll(keepingCapacity: true)
        traceSamples.removeAll(keepingCapacity: true)
        lock.lock()
        lastStats = now
        lock.unlock()
    }
}

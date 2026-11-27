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
import Metal
import MetalFX
import MetalPerformanceShaders
import QuartzCore
import simd

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float2 uv; };
struct Uniforms { float3x3 m; float3 offset; float4 boost; float4 chroma; };  // boost: knee, source peak, target peak, on; chroma.x: 0 soft, 1 balanced, 2 sharp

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
float2 sampleChroma(texture2d<float, access::read> t, float2 uv, int mode) {
    float2 size = float2(t.get_width(), t.get_height());
    float2 p = uv * size - 0.5;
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
    float2 cbcr = sampleChroma(chroma, in.uv, int(u.chroma.x + 0.5));
    float3 ycc = float3(luma.sample(s, in.uv).r, cbcr) - u.offset;
    float3 rgb = saturate(u.m * ycc);
    if (u.boost.w > 0.5) {
        float3 lin = pqToNits(rgb);
        float peak = max(lin.r, max(lin.g, lin.b));
        if (peak > u.boost.x) rgb = nitsToPQ(lin * (expand(peak, u.boost) / peak));
    }
    return float4(rgb, 1.0);
}
"""

private struct Uniforms {
    var m: simd_float3x3
    var offset: simd_float3
    var boost = simd_float4(0, 0, 0, 0)
    var chroma = simd_float4(1, 0, 0, 0)

}

final class RenderView: NSView {
    var onKey: ((UInt16, Bool) -> Void)?
    /// How 1080p becomes the panel's resolution (U cycles). Neural modes run FSRCNNX on luma for a
    /// sharp 2x frame, then Lanczos fits it to the window; MetalFX/bilinear upscale directly.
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
    /// Brightest the source has been recently (nits), from the decoder. The curve maps this to 1000.
    var sourcePeakNits: Double = 400
    private let boostKnee: Float = 200, boostTarget: Float = 1000
    /// Smooth out banding and blocky gradients before upscaling (D toggles, remembered).
    private(set) var cleanup = UserDefaults.standard.object(forKey: "cleanup") as? Bool ?? true
    /// Contrast-adaptive sharpening after scaling, 0...1 (K or the settings panel).
    private(set) var sharpness = UserDefaults.standard.object(forKey: "sharpness") as? Float ?? 0.5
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
    /// Live fps readout drawn into the frame (F toggles, remembered).
    private(set) var showFPS = UserDefaults.standard.bool(forKey: "fpsOverlay")
    private lazy var fpsOverlay = FPSOverlay(device: device)
    private var lastGenerated = 0
    /// Records the window's picture to ~/Movies (R toggles).
    private(set) lazy var recorder = Recorder(device: device)

    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var queue = device.makeCommandQueue()!
    private let metalLayer = CAMetalLayer()
    private var textureCache: CVMetalTextureCache!
    private var pipeline: MTLRenderPipelineState!
    private var scaler: MTLFXSpatialScaler?
    private var scalerHDR: Bool?
    private lazy var bilinear = MPSImageBilinearScale(device: device)
    // Downscaling (e.g. a 4K stream into a 3024-wide window) needs a proper filter; bilinear aliases.
    private lazy var lanczos = MPSImageLanczosScale(device: device)
    private var rgbTexture: MTLTexture?
    private var outputTexture: MTLTexture?
    /// CAS destination. Sharpening reads `outputTexture` and writes here, so neighbouring threads never
    /// see each other's partially sharpened pixels (an in-place read_write texture has no such ordering).
    private var sharpenTexture: MTLTexture?
    private var link: CADisplayLink?
    private var layerIsHDR: Bool?
    private var warnedFormat = false

    private let lock = NSLock()

    private struct QueuedFrame {
        let buffer: CVPixelBuffer
        let submittedAt: CFTimeInterval
        let generated: Bool
    }
    /// Decoded frames waiting for a screen refresh. Wi-Fi delivers frames in bursts, so keeping only
    /// the newest one threw away the first of every pair; a short queue shows both on successive
    /// refreshes instead. Capped so a slow display can't build up latency.
    private var pending: [QueuedFrame] = []
    private let maxQueued = 2
    /// Restore the old six-frame interpolation queue for unstable Wi-Fi (--buffered).
    private(set) var buffered = false
    private var queuePeak = 0
    private var queueLimit: Int {
        guard interpolating else { return 1 }
        if buffered { return maxQueued + 4 }
        switch interpolationMode {
        case .fps60: return cadence.halfRate ? 3 : 1
        case .fps120: return cadence.halfRate ? 5 : 3
        case .off: return maxQueued
        }
    }

    /// Frame generation target (I cycles Off, 60, 120). 60 only generates for a 30 fps source and
    /// runs in Balanced or Max; 120 also generates for 60 fps and needs Max.
    private(set) var interpolationMode: InterpolationMode = {
        if let raw = UserDefaults.standard.string(forKey: "interpolateMode") {
            if raw == "90" { return .fps60 }  // the old 90 mode could not hold its cadence; prefer 60
            if let mode = InterpolationMode(rawValue: raw) { return mode }
        }
        if let old = UserDefaults.standard.object(forKey: "interpolate") as? Bool { return old ? .fps60 : .off }
        return .fps60
    }()
    private lazy var interpolator = FrameInterpolator(device: device)
    private var interpolationAllowed: Bool {
        switch interpolationMode {
        case .off: return false
        case .fps60: return power != .cool
        case .fps120: return power == .max
        }
    }
    var interpolating: Bool {
        interpolationMode != .off && FrameInterpolator.isSupported && !interpTooSlow && interpolationAllowed
    }
    private var wasInterpolating = false
    private(set) var interpTooSlow = false  // 30 fps at 120 exceeds the model; 60 runs at full size
    /// Detects 30 fps games inside the 60 fps stream (repeated frames).
    let cadence = FrameCadence()

    // MARK: - Power

    /// How hard the GPU works (E cycles, remembered). The Mac also steps down on its own when macOS
    /// reports it's getting hot, and goes to Cool on battery or in Low Power Mode; plugging the charger
    /// back in restores the chosen mode.
    /// GPU work per frame on the M5 Pro at full clock (busy % is misleading: the GPU clocks down):
    ///   Max:      90 or 120 fps interpolation + Neural HQ on real frames; interpolation dominates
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
    private var interpSkipped = 0

    private var presented = 0
    private var gpuMsSum = 0.0
    private var lastStats = CACurrentMediaTime()
    var extraStats: (() -> String)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)

        let lib = try! device.makeLibrary(source: shaderSource, options: nil)
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = lib.makeFunction(name: "vmain")
        pd.fragmentFunction = lib.makeFunction(name: "fmain")
        pd.colorAttachments[0].pixelFormat = .rgba16Float
        pipeline = try! device.makeRenderPipelineState(descriptor: pd)
        splitCompose = try! device.makeComputePipelineState(function: lib.makeFunction(name: "splitCompose")!)
        casPipeline = try! device.makeComputePipelineState(function: lib.makeFunction(name: "cas")!)

        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.framebufferOnly = false  // we blit into the drawable
        metalLayer.contentsGravity = .resizeAspect
        metalLayer.backgroundColor = NSColor.black.cgColor
        wantsLayer = true
        layer = metalLayer
        PowerSource.startWatching()
    }

    required init?(coder: NSCoder) { fatalError() }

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
        if isFullScreen && !keepsCursor { NSCursor.setHiddenUntilMouseMoves(true) }  // takes effect without waiting for a move
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
        fullScreenObservers = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in
                self?.fullScreenChanged()
            }
        }
        guard window != nil, link == nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    // MARK: - Settings (keys and the settings panel both go through these)

    /// Called after any setting changes, so the settings panel can show it.
    var onSettingsChanged: (() -> Void)?
    /// S (or Cmd-,) shows and hides the settings panel.
    var onToggleSettings: (() -> Void)?

    func setUpscale(_ u: Upscale) {
        upscale = u
        UserDefaults.standard.set(u.rawValue, forKey: "upscale")
        print("render: upscaling with \(upscale.rawValue)")
        onSettingsChanged?()
    }
    func setInterpolation(_ mode: InterpolationMode) {
        if mode != .off && !FrameInterpolator.isSupported {
            print("render: frame interpolation needs macOS 26")
            return
        }
        interpTooSlow = false
        interpolationMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "interpolateMode")
        print("render: frame generation \(mode.displayName)")
        onSettingsChanged?()
    }
    func setChromaFilter(_ f: ChromaFilter) {
        chromaFilter = f
        UserDefaults.standard.set(f.rawValue, forKey: "chromaFilter")
        print("render: chroma filter \(f.displayName)")
        onSettingsChanged?()
    }
    func setBuffered(_ on: Bool) {
        buffered = on
        print("render: queue \(on ? "buffered (up to 6 frames)" : "low-latency")")
    }
    func setPower(_ p: Power) {
        interpTooSlow = false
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
        cleanup = on
        UserDefaults.standard.set(on, forKey: "cleanup")
        print("render: artifact clean-up \(on ? "on" : "off")")
        onSettingsChanged?()
    }
    func setSharpness(_ s: Float) {
        sharpness = min(max(s, 0), 1)
        print(String(format: "render: sharpness %.2f", sharpness))
        UserDefaults.standard.set(sharpness, forKey: "sharpness")
        onSettingsChanged?()
    }
    func setCompare(_ on: Bool) {
        compare = on
        print("render: split-screen compare \(on ? "on" : "off")")
        onSettingsChanged?()
    }
    var isRecording: Bool { recorder?.isRecording ?? false }
    func toggleRecording() {
        guard let recorder else { print("record: unavailable"); return }
        if recorder.isRecording { recorder.end() }
        else if let out = outputTexture { recorder.begin(width: out.width, height: out.height) }
        else { print("record: nothing on screen yet") }
        onSettingsChanged?()
    }
    func setShowFPS(_ on: Bool) {
        showFPS = on
        UserDefaults.standard.set(on, forKey: "fpsOverlay")
        print("render: fps overlay \(on ? "on" : "off")")
        onSettingsChanged?()
    }
    func setEnhancedLook(_ on: Bool) {
        enhanceLook = on
        UserDefaults.standard.set(on, forKey: "enhancedLook")
        print("render: enhanced look \(on ? "on" : "off")")
        onSettingsChanged?()
    }
    func setAIGrade(_ on: Bool) {
        aiGrade = on
        UserDefaults.standard.set(on, forKey: "aiGrade")
        grade?.reset()
        print("render: AI grade \(on ? "on" : "off")" + (on && grade == nil ? " (unavailable)" : ""))
        onSettingsChanged?()
    }
    func setAIGradeStrength(_ s: Float) {
        aiGradeStrength = min(max(s, 0), 1.5)
        UserDefaults.standard.set(aiGradeStrength, forKey: "aiGradeStrength")
        onSettingsChanged?()
    }
    func setHighlightBoost(_ on: Bool) {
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
        case "h" where !cmd: setHighlightBoost(!highlightBoost)
        case "s" where !cmd: onToggleSettings?()
        case "c" where !cmd: setCompare(!compare)
        case "f" where !cmd: setShowFPS(!showFPS)
        case "l" where !cmd: setEnhancedLook(!enhanceLook)
        case "g" where !cmd: setAIGrade(!aiGrade)
        case "r" where !cmd: toggleRecording()
        case "q" where cmd: NSApp.terminate(nil)
        default: onKey?(event.keyCode, true)
        }
    }

    override func keyUp(with event: NSEvent) { onKey?(event.keyCode, false) }

    /// Called from the decoder thread. 60 fps mode only touches the interpolator for a 30 fps source;
    /// a native 60 fps stream goes straight to the render queue.
    func submit(_ pixelBuffer: CVPixelBuffer) {
        let on = interpolating
        let mode = interpolationMode
        let submittedAt = CACurrentMediaTime()
        if on != wasInterpolating {
            wasInterpolating = on
            interpolator?.reset()  // don't blend with a frame from before the pause
        }
        let repeatFrame = cadence.observe(pixelBuffer)
        let needsGeneration = on && (mode == .fps120 || cadence.halfRate)
        if !cadence.halfRate && interpTooSlow { interpTooSlow = false }
        if interpolationMode == .fps120, interpolating, cadence.halfRate, let ip = interpolator,
           ip.lastMs > 40, !interpTooSlow {
            interpTooSlow = true
            print(String(format: "interpolation: 30 fps source needs %.0f ms per frame for 120; staying at 60 fps", ip.lastMs))
        }
        let generate: Bool
        if needsGeneration, !interpTooSlow {
            lock.lock()
            generate = interpBacklog < 2
            if generate { interpBacklog += 1 } else { interpSkipped += 1 }
            lock.unlock()
        } else {
            generate = false
        }
        if let ip = interpolator {
            // Every decoded frame goes through one serial interpolator queue, including frames
            // shown without an in-between. A busy model then costs smoothness, never ordering:
            // enqueueing a real frame directly here let it overtake an older generated frame and
            // produced the visible "rewind and recover" jump.
            ip.push(pixelBuffer, repeatFrame: repeatFrame, halfRate: cadence.halfRate, mode: mode,
                    generate: generate,
                    completion: { [weak self] in
                        guard generate, let self else { return }
                        self.lock.lock()
                        self.interpBacklog = max(0, self.interpBacklog - 1)
                        self.lock.unlock()
                    },
                    emit: { [weak self] pb, generated in
                        self?.enqueue(pb, submittedAt: submittedAt, generated: generated)
                    })
        } else {
            enqueue(pixelBuffer, submittedAt: submittedAt)
        }
    }

    private func enqueue(_ pixelBuffer: CVPixelBuffer, submittedAt: CFTimeInterval, generated: Bool = false) {
        lock.lock()
        pending.append(QueuedFrame(buffer: pixelBuffer, submittedAt: submittedAt, generated: generated))
        // Frame generation delivers a pair (generated, real). When the display is late, drop the
        // optional in-between before a real picture: dropping the real frame is what made the
        // cadence stutter and the picture jump.
        let limit = queueLimit
        while pending.count > limit {
            if let i = pending.firstIndex(where: { $0.generated }) {
                pending.remove(at: i)
            } else {
                pending.removeFirst()
            }
            dropped += 1
        }
        queuePeak = max(queuePeak, pending.count)
        received += 1
        lock.unlock()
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
                               chroma: simd_float4(Float(chromaFilter.shaderIndex), 0, 0, 0)),
            hdr: hdr, bits: bits)
    }

    private func configureLayer(hdr: Bool) {
        streamHDR = hdr
        guard layerIsHDR != hdr else { return }
        layerIsHDR = hdr
        metalLayer.wantsExtendedDynamicRangeContent = hdr
        if hdr {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
            metalLayer.edrMetadata = CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000, opticalOutputScale: 203)
        } else {
            // Present SDR as sRGB. CoreGraphics' ITU-R BT.709 space decodes with
            // BT.1886 display gamma and crushed near-black; chiaki's OpenGL path
            // also treats the video as plain sRGB, which is the reference users see.
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metalLayer.edrMetadata = nil
        }
    }

    // MARK: - Sizing

    /// Largest size with the source's aspect ratio that fits the view, in device pixels.
    private func targetSize(srcW: Int, srcH: Int) -> (Int, Int) {
        let scale = window?.backingScaleFactor ?? 2
        let vw = bounds.width * scale, vh = bounds.height * scale
        let s = min(vw / CGFloat(srcW), vh / CGFloat(srcH))
        return (max(2, Int(CGFloat(srcW) * s) & ~1), max(2, Int(CGFloat(srcH) * s) & ~1))
    }

    private func makeTexture(_ w: Int, _ h: Int) -> MTLTexture? {
        let td = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead, .shaderWrite]
        td.storageMode = .private
        return device.makeTexture(descriptor: td)
    }

    private func prepare(srcW: Int, srcH: Int, outW: Int, outH: Int) {
        let scale = window?.backingScaleFactor ?? 2
        if metalLayer.contentsScale != scale {
            print(String(format: "render: layer contentsScale %.1f -> %.1f (bounds %.0f×%.0f, drawable %.0f×%.0f)",
                         metalLayer.contentsScale, scale, bounds.width, bounds.height,
                         metalLayer.drawableSize.width, metalLayer.drawableSize.height))
            metalLayer.contentsScale = scale
        }
        if rgbTexture?.width != srcW || rgbTexture?.height != srcH {
            rgbTexture = makeTexture(srcW, srcH)
            outputTexture = nil
        }
        let sizeMatches = outputTexture?.width == outW && outputTexture?.height == outH
        let modeMatches = scalerHDR == layerIsHDR
        if sizeMatches, modeMatches { return }
        if !sizeMatches {
            outputTexture = makeTexture(outW, outH)
            metalLayer.drawableSize = CGSize(width: outW, height: outH)
        }

        scaler = nil
        scalerHDR = nil
        if useMetalFX, outW >= srcW, outH >= srcH {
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
    /// Diagnostics for --verbose: display-link ticks, frames taken, drawables refused.
    private(set) var ticks = 0, taken = 0, noDrawable = 0

    @objc private func tick(_ link: CADisplayLink) {
        if !loggedDisplay, let screen = window?.screen {
            loggedDisplay = true
            let hz = 1 / max(link.targetTimestamp - link.timestamp, 0.001)
            print(String(format: "display: %@ | link %.0f Hz (screen max %ld Hz) | EDR headroom now %.1fx, potential %.1fx, reference %.1fx | backing scale %.0f",
                         screen.localizedName, hz, screen.maximumFramesPerSecond,
                         screen.maximumExtendedDynamicRangeColorComponentValue,
                         screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
                         screen.maximumReferenceExtendedDynamicRangeColorComponentValue,
                         window?.backingScaleFactor ?? 0))
        }
        ticks += 1
        // A 30->60 frame pair arrives together. Present at most once per 60 Hz interval, but start
        // from the last presentation instead of a fixed every-other-tick phase: a frame that lands
        // just after a consume tick otherwise waits a whole extra display refresh.
        if interpolating && interpolationMode == .fps60 && cadence.halfRate {
            let refresh = max(link.targetTimestamp - link.timestamp, 0.001)
            let interval = max(refresh, 1.0 / 60.0)
            if CACurrentMediaTime() - lastPresentAt < interval - 0.001 { return }
        }
        lock.lock()
        let frame = pending.isEmpty ? nil : pending.removeFirst()
        lock.unlock()
        guard let frame else { return }
        lastPresentAt = CACurrentMediaTime()
        let pb = frame.buffer
        let submittedAt = frame.submittedAt
        taken += 1
        guard let info = describe(pb) else {
            if !warnedFormat {
                warnedFormat = true
                print("render: unsupported pixel format \(CVPixelBufferGetPixelFormatType(pb))")
            }
            return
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
        else { return }

        configureLayer(hdr: info.hdr)
        let (outW, outH) = targetSize(srcW: srcW, srcH: srcH)
        prepare(srcW: srcW, srcH: srcH, outW: outW, outH: outH)
        guard let rgb = rgbTexture, let outTexture = outputTexture else { return }
        var out = outTexture
        guard let drawable = metalLayer.nextDrawable(), let cb = queue.makeCommandBuffer() else {
            noDrawable += 1
            // No free drawable this refresh: keep the frame for the next one instead of losing it.
            lock.lock()
            pending.insert(frame, at: 0)
            lock.unlock()
            return
        }

        // Neural path: FSRCNNX doubles the luma, Lanczos fits that single channel to the window, then the
        // colour conversion (and highlight boost) runs once, straight into the output at window size.
        // Only used when the window is bigger than the source.
        // Clean-up runs first, on the decoded planes, so neither the network nor MetalFX sharpens the steps.
        var luma = decodedLuma, chroma = decodedChroma
        let cleaning = cleanup && cleaner != nil
        if cleaning, let (l, c) = cleaner?.encode(cb, luma: luma, chroma: chroma, bits: info.bits) { (luma, chroma) = (l, c) }
        let direct = outW == srcW && outH == srcH
        var lumaIn = luma, target = direct ? out : rgb, neural = false
        // Both the real and the generated frames go through the same network. Mixing HQ on real
        // frames with the fast network on in-betweens made the picture alternate between sharp and
        // soft at 60 fps. In-betweens are full 1080p now, so there is no resolution switch either.
        let useHQ = upscale == .neuralHQ && power >= .balanced
        let net = useHQ ? neuralHQ : upscale == .neuralHQ || upscale == .neuralFast ? neuralFast : nil
        if let net, outW > srcW, let luma2x = net.encode(cb, luma: luma) {
            if lumaOutTexture?.width != outW || lumaOutTexture?.height != outH {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: outW, height: outH, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite]
                d.storageMode = .private
                lumaOutTexture = device.makeTexture(descriptor: d)
            }
            if let lumaOut = lumaOutTexture {
                // FSRCNNX is 2x (3840 wide). Lanczos fits that to the window in one resample, also when
                // the window is slightly wider (4112): bilinear there would soften the reconstructed edge.
                lanczos.encode(commandBuffer: cb, sourceTexture: luma2x, destinationTexture: lumaOut)
                lumaIn = lumaOut; target = out; neural = true
            }
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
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
        } else if !useMetalFX || scaler != nil {
            bilinear.encode(commandBuffer: cb, sourceTexture: rgb, destinationTexture: out)
        } else {
            lanczos.encode(commandBuffer: cb, sourceTexture: rgb, destinationTexture: out)
        }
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
        if showFPS { fpsOverlay?.encode(cb, frame: out, hdr: info.hdr) }
        if let recorder, recorder.isRecording { recorder.capture(cb, frame: out, hdr: info.hdr) }
        if let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: out, to: drawable.texture)
            blit.endEncoding()
        }
        cb.present(drawable)
        let p = power
        if p != loggedPower {
            loggedPower = p
            print("render: power \(p.name)" + (p != powerChoice ? " (stepped down from \(powerChoice.name): \(powerLimitReason))" : ""))
            onSettingsChanged?()
        }
        let generating = interpolating && (cadence.halfRate || interpolationMode == .fps120)
        let netName = upscale == .neuralHQ && p >= .balanced ? "Neural HQ" : "Neural fast"
        let scalerName = neural ? (upscale == .neuralHQ && p >= .balanced ? "Neural HQ" : "Neural fast")
            : fx != nil ? "MetalFX" : direct ? "native" : useMetalFX ? "Lanczos" : "bilinear"
        let fpsTarget = interpolationMode == .fps60 ? 60 : 120
        let cadenceName = cadence.halfRate ? "30->\(fpsTarget)" : "60->\(fpsTarget)"
        let interp = generating ? String(format: "%d fps (%@ interp %.1f ms) ", fpsTarget, cadenceName, interpolator?.lastMs ?? 0) : ""
        var mode = p.name + " | " + interp + (neural ? netName : scalerName) + (info.hdr ? " HDR" : " SDR")
        mode += cleaning ? " clean" : ""
        mode += (aiGrading ? String(format: " ai-grade %.1f", aiGradeStrength) : "")
        mode += grading ? " look" : ""
        mode += (boosting ? String(format: " boost %.0f->%.0f nits", srcPeak, boostTarget) : "")
        mode += compare ? " | compare" : ""
        mode += isRecording ? " | REC" : ""
        mode += showFPS ? " | fps overlay" : ""
        cb.addCompletedHandler { [weak self] cb in
            _ = (lumaRef, chromaRef, pb)  // keep the source frame alive until the GPU is done with it
            let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            let latency = (CACurrentMediaTime() - submittedAt) * 1000  // submit -> GPU ready, a lower bound
            DispatchQueue.main.async {
                self?.record(gpuMs: ms, latencyMs: latency, mode: mode, scaler: neural ? netName : scalerName, src: (srcW, srcH), out: (outW, outH))
            }
        }
        cb.commit()
    }

    private func record(gpuMs: Double, latencyMs: Double, mode: String, scaler: String, src: (Int, Int), out: (Int, Int)) {
        presented += 1
        gpuMsSum += gpuMs
        latencySamples.append(latencyMs)
        let now = CACurrentMediaTime()
        let dt = now - lastStats
        guard dt >= 1 else { return }
        let clock = String(Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()))
        lock.lock()
        let got = received, skipped = dropped, peak = queuePeak, ipSkip = interpSkipped
        received = 0
        dropped = 0
        interpSkipped = 0
        queuePeak = pending.count
        let sorted = latencySamples.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        lock.unlock()
        let gameRateNote = cadence.gameFPS > 0 ? " game \(cadence.gameFPS) fps," : ""
        var line = clock + " " + String(
            format: "%@ | %dx%d -> %dx%d |\(gameRateNote) in %.0f fps, shown %.0f fps, skipped %d | GPU %.2f ms | latency p50 %.0f ms p95 %.0f ms | queue peak %d",
            mode, src.0, src.1, out.0, out.1,
            Double(got) / dt, Double(presented) / dt, skipped, gpuMsSum / Double(presented), p50, p95, peak)
        if ipSkip > 0 { line += " | interp skip \(ipSkip)" }
        if let extra = extraStats?(), !extra.isEmpty { line += " | " + extra }
        activeScaler = scaler
        window?.title = line
        onSettingsChanged?()
        // Overlay: frames on screen, the game's own frame rate (new pictures from the PS5, not counting
        // repeats in its 60 fps stream) and how many frames were generated, as separate facts.
        let shown = Int((Double(presented) / dt).rounded())
        let gen = (interpolator?.generated ?? 0)
        let genPerSec = Int((Double(gen - lastGenerated) / dt).rounded())
        lastGenerated = gen
        var hud = "\(shown) fps on screen"
        if cadence.gameFPS > 0 { hud += "  ·  game \(cadence.gameFPS) fps" }
        if interpolating && genPerSec > 0 { hud += "  ·  \(genPerSec) generated" }
        hud += String(format: "  ·  %@  ·  %.1f ms GPU  ·  %.0f ms latency", scaler, gpuMsSum / Double(presented), p50)
        // Frame generation runs in VideoToolbox, outside the render time above.
        if interpolating, let ip = interpolator { hud += String(format: " + %.1f ms frame gen", ip.lastMs) }
        fpsOverlay?.update(hud, pixelSize: CGFloat(out.1) * 0.022)
        if let recorder, recorder.isRecording { recorder.note(line) }
        print(line)
        presented = 0
        gpuMsSum = 0
        latencySamples.removeAll(keepingCapacity: true)
        lastStats = now
    }
}

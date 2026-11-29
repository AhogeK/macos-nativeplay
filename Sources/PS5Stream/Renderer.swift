// Renders decoded 8-bit 4:2:0 SDR YCbCr into a 1080p RGBA16F texture, then upscales that
// texture once with Catmull-Rom into the drawable's native pixel size. The layer is tagged
// sRGB and never rescales the finished image, so the window server does not add a second blur.
//
// Artifact clean-up (D or the settings panel) runs on the decoded planes before conversion: a
// two-scale, edge-protected deband that hides the 8-bit stream's blocky gradients.

import AppKit
import CoreVideo
import FramePlanning
import Metal
import QuartzCore
import simd
import Darwin

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float2 uv; };
struct Uniforms { float3x3 m; float3 offset; float4 chroma; float scale; };

vertex VOut vmain(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}
fragment float4 fmain(VOut in [[stage_in]],
                      texture2d<float> luma [[texture(0)]],
                      texture2d<float> chroma [[texture(1)]],
                      constant Uniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    // Chroma is a quarter of the luma resolution, so a hardware bilinear fetch is a two-pixel
    // blur on colour edges: the faithful reconstruction of a 4:2:0 source. H.264/HEVC 4:2:0 is
    // left-sited by default; the shift lines it up with the centred luma samples.
    float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
    float3 ycc = float3(luma.sample(s, in.uv).r, chroma.sample(s, cuv).rg) * u.scale - u.offset;
    float3 rgb = saturate(u.m * ycc);
    return float4(rgb, 1.0);
}

// Catmull-Rom is sharper than the compositor's bilinear stretch without Lanczos ringing.
static float4 catmullWeights(float t) {
    float t2 = t * t;
    float t3 = t2 * t;
    return float4(-0.5 * t + t2 - 0.5 * t3,
                  1.0 - 2.5 * t2 + 1.5 * t3,

                  0.5 * t + 2.0 * t2 - 1.5 * t3,
                  -0.5 * t2 + 0.5 * t3);
}
// Resample in PQ, not linear light: a -7.4% Catmull-Rom lobe on a 10->1000 nit
// edge would subtract ~73 nits in linear light and produce a black halo.
fragment float4 pfrag(VOut in [[stage_in]],
                      texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float2 size = float2(src.get_width(), src.get_height());
    float2 coord = in.uv * size - 0.5;
    float2 base = floor(coord);
    float2 f = coord - base;
    float4 wx = catmullWeights(f.x);
    float4 wy = catmullWeights(f.y);
    float4 c = float4(0.0);
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            float2 uv = (base + float2(float(x - 1), float(y - 1)) + 0.5) / size;
            c += src.sample(s, clamp(uv, 0.0, 1.0)) * wx[x] * wy[y];
        }
    }
    return float4(max(c.rgb, 0.0), 1.0);
}
fragment float4 copyfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    return float4(src.sample(s, in.uv).rgb, 1.0);
}
"""

private struct Uniforms {
    var m: simd_float3x3
    var offset: simd_float3
    var chroma = simd_float4(0, 0, 0, 0)
    var scale: Float = 1
}

final class RenderView: NSView {
    var onKey: ((UInt16, Bool) -> Void)?
    /// Smooth out banding and blocky gradients on the decoded planes (D toggles, remembered).
    private(set) var cleanup: Bool = {
        let d = UserDefaults.standard
        if d.bool(forKey: "stage2DebandV1") {
            return d.object(forKey: "cleanup") as? Bool ?? true
        }
        d.set(true, forKey: "cleanup")
        d.set(true, forKey: "stage2DebandV1")
        return true
    }()
    private lazy var cleaner = ArtifactCleaner(device: device)
    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var queue = device.makeCommandQueue()!
    private let metalLayer = CAMetalLayer()
    private var presentTexture: MTLTexture?
    private var textureCache: CVMetalTextureCache!
    private var pipeline: MTLRenderPipelineState!
    private var presentPipeline: MTLRenderPipelineState!
    private var copyPipeline: MTLRenderPipelineState!
    private var displayLink: CADisplayLink?
    private var activity: NSObjectProtocol?
    private var occlusionObserver: NSObjectProtocol?
    private var viewVisible = true
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenAsleep = false
    private var sessionInactive = false
    private var renderingPaused = false
    private var occlusionPaused = false
    /// Test-only: keep rendering while the window is occluded/backgrounded.
    private let ignoresOcclusion =
        ProcessInfo.processInfo.environment["PS5STREAM_IGNORE_OCCLUSION"] == "1"
    private var occlusionPauseWork: DispatchWorkItem?
    private var presentLock = NSLock()
    private lazy var renderQueue = DispatchQueue(label: "ps5stream.render", qos: .userInteractive)
    private let renderWake = DispatchSemaphore(value: 0)
    private var renderStop = false
    private var renderRequestedAt: CFTimeInterval = 0
    private var renderTargetAt: CFTimeInterval = 0
    private var renderLinkDuration: CFTimeInterval = 1.0 / 60.0
    /// Main-thread-only view geometry, cached so the render queue never touches AppKit.
    private var cachedHasWindow = false
    private var cachedScale: CGFloat = 2
    private var cachedMaxFPS: Double = 60
    private var cachedDrawableSize: (width: Int, height: Int) = (0, 0)
    private var warnedFormat = false
    private var warnedCleaner = false
    private var edrConfigured: Bool?
    private var hdrActive = false
    private let lock = NSLock()

    private struct QueuedFrame {
        let buffer: CVPixelBuffer
        let decodeAt: CFTimeInterval
        let trace: FrameTrace
        var emittedAt: CFTimeInterval = 0
        var submittedAt: CFTimeInterval { decodeAt }
    }
    private struct ReadyFrame {
        var frame: QueuedFrame
        let slot: ReadyTexturePool.Slot
        let out: (width: Int, height: Int)
        let view: (x: Int, y: Int, width: Int, height: Int)
    }
    /// Decoded frames waiting for a screen refresh. Wi-Fi delivers frames in bursts, so keeping
    /// only the newest one threw away the first of every pair; a short queue shows both on
    /// successive refreshes instead. Capped so a slow display can't build up latency.
    private var pending: [QueuedFrame] = []
    private let queueLimit = 3
    private var ready: [ReadyFrame] = []
    private let readyPool: ReadyTexturePool
    private let preRenderWake = DispatchSemaphore(value: 0)
    private let presentWake = DispatchSemaphore(value: 0)
    private lazy var presentQueue = DispatchQueue(label: "ps5stream.present", qos: .userInteractive)
    private var lowLatencyPacer = LowLatencyPacer()
    private(set) var lowLatency = ProcessInfo.processInfo.environment["PS5STREAM_SYNC_OFF"] == "1"
        || UserDefaults.standard.bool(forKey: "lowLatency")
    private lazy var preRenderQueue = DispatchQueue(label: "ps5stream.prerender", qos: .userInteractive)
    private var queuePeak = 0
    private var frameGapSince: CFTimeInterval = 0
    private var maxFrameGapMs = 0.0
    private var frameGapSamples = 0
    private var realAgeSamples: [Double] = []
    private var presentGapSamples: [Double] = []
    private var squeezedPresents = 0
    private var lastPresentSampleAt: CFTimeInterval = 0
    private var received = 0
    private var dropped = 0
    private var latencySamples: [Double] = []
    private var hudFrameTimes: [Double] = []
    private let performanceSampler = PerformanceSampler()
    private let heartbeatSampler = PerformanceSampler()
    private var baselineSwapMB: Double?
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    private let telemetryQueue = DispatchQueue(label: "ps5stream.telemetry", qos: .userInitiated)
    private let heartbeatQueue = DispatchQueue(label: "ps5stream.heartbeat", qos: .utility)
    private var heartbeatTimer: DispatchSourceTimer?
    private var lastWatchdogDecodeAt: CFTimeInterval = 0
    private var lastWatchdogEmitAt: CFTimeInterval = 0
    private var failDescribe = 0
    private var failTexture = 0
    private var failCommandBuffer = 0
    private var failEncoder = 0
    private var skipNoPending = 0
    private var skipThrottle = 0
    private var presentationGate = PresentationGate()
    private var lastNoPendingSample = 0
    private var lastThrottleSample = 0
    private var pacerHolds = 0
    private var lastPacerHoldSample = 0
    private let stallWatchdog = StallWatchdog()
    private var lastPresentProgressAt = CACurrentMediaTime()
    private var watchdogWakes = 0
    private var lastCBStatus = "none"
    private var lastCBError = "none"
    private var lastPresentCallbacksSample = 0
    private var cbCommitted = 0
    private var cbCompleted = 0
    private var cbStatusErrors = 0
    private var presCallbacks = 0
    private var presTimeZeroFallbacks = 0
    private var presented = 0
    /// Hard caps for native resources that are otherwise released by callbacks. If the
    /// compositor stops completing, no new work is admitted until a callback catches up.
    private var preRenderInFlight = 0
    private var presentInFlight = 0
    private var lastTextureCacheFlush: CFTimeInterval = 0
    private var gpuMsSum = 0.0
    private var lastStats = CACurrentMediaTime()
    /// Backlog streaks (limit edge and stuck one-frame) that drive the drain rule.
    private var nativeDrainState = NativeDrainPolicy.State()
    /// Beats the drain rule lets past the presentation gate.
    private var nativeDrainBeats = 0
    private var memoryGuardTripped = false

    /// Bounded rings keep a long run flat in memory; capacity covers about a minute at 60 fps.
    private static let percentileCapacity = 4096
    var extraStats: ((Double) -> String)?
    var onMemoryPressure: (() -> Void)?

    // MARK: - Settings (keys and the settings panel both go through these)

    /// Called after any setting changes, so the settings panel can show it.
    var onSettingsChanged: (() -> Void)?
    /// S (or Cmd-,) shows and hides the settings panel.
    var onToggleSettings: (() -> Void)?

    /// Called once per second with the rich HUD values.
    var onHUDMetrics: ((HUDMetrics) -> Void)?
    /// Called when the HUD toggle or opacity changes, so the overlay can apply it immediately.
    var onHUDConfigChanged: (() -> Void)?
    private(set) var hudEnabled = UserDefaults.standard.object(forKey: "hudEnabled") as? Bool ?? true
    private(set) var hudOpacity = UserDefaults.standard.object(forKey: "hudOpacity") as? Double ?? 0.35

    func setHUDEnabled(_ on: Bool) {
        hudEnabled = on
        UserDefaults.standard.set(on, forKey: "hudEnabled")
        onHUDConfigChanged?()
    }

    func setHUDOpacity(_ value: Double) {
        hudOpacity = min(max(value, 0.1), 1)
        UserDefaults.standard.set(hudOpacity, forKey: "hudOpacity")
        onHUDConfigChanged?()
    }

    func setCleanup(_ on: Bool) {
        cleanup = on
        UserDefaults.standard.set(on, forKey: "cleanup")
        print("render: artifact clean-up \(on ? "on" : "off")")
        onSettingsChanged?()
    }


    /// Stage 0 diagnostic: dump the next decoded frame's planes and colour attachments.
    func armFrameDump() { FrameDump.arm() }

    /// Diagnostics for --verbose: display-link ticks, frames taken, drawables refused.
    private(set) var ticks = 0, taken = 0, noDrawable = 0

    override init(frame: NSRect) {
        readyPool = ReadyTexturePool(device: device, capacity: 2)
        super.init(frame: frame)
        let cacheAttributes: [CFString: Any] = [
            kCVMetalTextureCacheMaximumTextureAgeKey: 0.5
        ]
        CVMetalTextureCacheCreate(nil, cacheAttributes as CFDictionary, device, nil, &textureCache)

        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        print("render: pixel format rgba16f")
        if ignoresOcclusion {
            print("render: occlusion pause ignored (PS5STREAM_IGNORE_OCCLUSION=1)")
        }
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.contentsGravity = .resize
        metalLayer.maximumDrawableCount = 3
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.displaySyncEnabled = !lowLatency
        metalLayer.backgroundColor = NSColor.black.cgColor
        metalLayer.wantsExtendedDynamicRangeContent = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // drawableSize is set by cacheGeometry() once the view has a window and a backing scale.

        let lib = try! device.makeLibrary(source: shaderSource, options: nil)
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = lib.makeFunction(name: "vmain")
        pd.fragmentFunction = lib.makeFunction(name: "fmain")
        pd.colorAttachments[0].pixelFormat = metalLayer.pixelFormat
        pipeline = try! device.makeRenderPipelineState(descriptor: pd)
        let ppd = MTLRenderPipelineDescriptor()
        ppd.vertexFunction = lib.makeFunction(name: "vmain")
        ppd.fragmentFunction = lib.makeFunction(name: "pfrag")
        ppd.colorAttachments[0].pixelFormat = metalLayer.pixelFormat
        presentPipeline = try! device.makeRenderPipelineState(descriptor: ppd)
        let cpd = MTLRenderPipelineDescriptor()
        cpd.vertexFunction = lib.makeFunction(name: "vmain")
        cpd.fragmentFunction = lib.makeFunction(name: "copyfrag")
        cpd.colorAttachments[0].pixelFormat = metalLayer.pixelFormat
        copyPipeline = try! device.makeRenderPipelineState(descriptor: cpd)

        wantsLayer = true
        layer = metalLayer
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "PS5Stream remote video presentation")
        let heartbeat = DispatchSource.makeTimerSource(queue: heartbeatQueue)
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.critical], queue: heartbeatQueue)
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            self.triggerMemoryEmergency("kernel memory pressure critical",
                                        sample: self.heartbeatSampler.sample())
        }
        pressure.resume()
        memoryPressureSource = pressure
        heartbeat.schedule(deadline: .now() + 1, repeating: 1)
        heartbeat.setEventHandler { [weak self] in self?.heartbeatTick() }
        heartbeat.resume()
        heartbeatTimer = heartbeat
        startRenderLoop()
        startPreRenderLoop()
        startPresentLoop()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        heartbeatTimer?.cancel()
        try? FileManager.default.removeItem(at: TempArtifacts.heartbeatURL)
        displayLink?.invalidate()
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        occlusionPauseWork?.cancel()
        occlusionPauseWork = nil
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        lock.lock()
        renderStop = true
        lock.unlock()
        renderWake.signal()
        presentWake.signal()
        preRenderWake.signal()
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
        print("window: fullScreen \(isFullScreen) frame \(window?.frame ?? .zero) view \(bounds)")
        window?.invalidateCursorRects(for: self)
        if isFullScreen {
            NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        }
        if isFullScreen && !keepsCursor { NSCursor.setHiddenUntilMouseMoves(true) }  // takes effect without waiting for a move
    }

    // MARK: - Display link

    private func startRenderLoop() {
        renderQueue.async { [weak self] in
            while true {
                var stop = false
                autoreleasepool {
                    guard let self else { stop = true; return }
                    self.renderWake.wait()
                    // Coalesce display-link ticks that arrived while a frame was being encoded.
                    while self.renderWake.wait(timeout: .now()) == .success {}
                    self.lock.lock()
                    if self.renderStop { self.lock.unlock(); stop = true; return }
                    guard self.cachedHasWindow else { self.lock.unlock(); return }
                    let paused = self.renderingPaused
                    let tickAt = self.renderRequestedAt
                    let targetAt = self.renderTargetAt
                    let duration = self.renderLinkDuration
                    self.lock.unlock()
                    guard !paused, tickAt > 0 else { return }
                    self.renderFromDisplayLink(tickAt: tickAt, targetAt: targetAt, duration: duration)
                }
                if stop { return }
            }
        }
    }
    private func startPreRenderLoop() {
        preRenderQueue.async { [weak self] in
            while true {
                var stop = false
                autoreleasepool {
                    guard let self else { stop = true; return }
                    self.preRenderWake.wait()
                    while self.preRenderWake.wait(timeout: .now()) == .success {}
                    self.lock.lock()
                    if self.renderStop { self.lock.unlock(); stop = true; return }
                    let hasPending = !self.pending.isEmpty
                    let out = self.cachedDrawableSize
                    let can = self.cachedHasWindow
                    let paused = self.renderingPaused
                    self.lock.unlock()
                    guard can, hasPending, !paused, out.width > 0, out.height > 0 else { return }
                    self.lock.lock()
                    let readyDepth = self.ready.count
                    let tooMany = self.preRenderInFlight >= 2
                    self.lock.unlock()
                    guard readyDepth == 0, !tooMany else { return }
                    guard self.readyPool.ensure(width: out.width, height: out.height,
                                                format: .rgba16Float),
                          let slot = self.readyPool.borrow() else { return }
                    self.lock.lock()
                    guard !self.pending.isEmpty else {
                        self.lock.unlock()
                        self.releaseSlot(slot)
                        return
                    }
                    var frame = self.pending.removeFirst()
                    self.lock.unlock()
                    frame.emittedAt = CACurrentMediaTime()
                    if let readyFrame = self.preRender(frame: frame, slot: slot, out: out) {
                        self.lock.lock()
                        self.ready.append(readyFrame)
                        self.readyPool.markReadyForPresent(slot)
                        let low = self.lowLatency
                        self.lock.unlock()
                        if low { self.presentWake.signal() }
                    } else {
                        self.releaseSlot(slot)
                    }
                    self.lock.lock()
                    let more = !self.pending.isEmpty
                    self.lock.unlock()
                    if more { self.preRenderWake.signal() }
                }
                if stop { return }
            }
        }
    }
    /// Low-latency presenter: decoupled from the decode thread and from CADisplayLink. The
    /// pre-render worker signals a ready frame; this serial queue acquires the drawable and blits.
    private func startPresentLoop() {
        presentQueue.async { [weak self] in
            while true {
                var stop = false
                autoreleasepool {
                    guard let self else { stop = true; return }
                    self.presentWake.wait()
                    while self.presentWake.wait(timeout: .now()) == .success {}
                    self.lock.lock()
                    if self.renderStop { self.lock.unlock(); stop = true; return }
                    let low = self.lowLatency
                    let paused = self.renderingPaused
                    self.lock.unlock()
                    guard low, !paused else { return }
                    self.presentReadyLoop()
                }
                if stop { return }
            }
        }
    }

    private func presentReadyLoop() {
        while true {
            var finished = false
            autoreleasepool {
                lock.lock()
                guard lowLatency, !renderingPaused, !ready.isEmpty else {
                    lock.unlock()
                    finished = true
                    return
                }
                let now = CACurrentMediaTime()
                switch lowLatencyPacer.decide(now: now) {
                case .hold(let until):
                    pacerHolds += 1
                    lock.unlock()
                    let delay = max(0, until - now)
                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.presentWake.signal()
                    }
                    finished = true
                    return
                case .commit:
                    break
                }
                // Reserve the present slot before touching the drawable. The ready frame stays in
                // the queue until the reservation succeeds, so there is no unlocked re-insert path.
                guard presentInFlight < 3 else {
                    lock.unlock()
                    finished = true
                    return
                }
                var readyFrame = ready.removeFirst()
                presentInFlight += 1
                lock.unlock()
                readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
                readyPool.markBorrowedByPresent(readyFrame.slot)
                readyFrame.frame.emittedAt = now
                readyFrame.frame.trace.markTick(now)
                readyFrame.frame.trace.markTarget(now)
                readyFrame.frame.trace.markDrawableRequested(now)
                presentLock.lock()
                guard let drawable = metalLayer.nextDrawable() else {
                    presentLock.unlock()
                    releaseSlot(readyFrame.slot)
                    finishPresentReservation()
                    lock.lock()
                    noDrawable += 1
                    dropped += 1
                    lock.unlock()
                    finished = true
                    return
                }
                readyFrame.frame.trace.markDrawableAcquired(CACurrentMediaTime())
                let rendered = presentReady(readyFrame, drawable: drawable)
                presentLock.unlock()
                lock.lock()
                if rendered {
                    lowLatencyPacer.noteCommitted(CACurrentMediaTime())
                } else {
                    dropped += 1
                }
                lock.unlock()
            }
            if finished { return }
        }
    }


    func setLowLatency(_ on: Bool) {
        lock.lock()
        guard on != lowLatency else { lock.unlock(); return }
        lowLatency = on
        lock.unlock()
        UserDefaults.standard.set(on, forKey: "lowLatency")
        metalLayer.displaySyncEnabled = !on
        lock.lock()
        presentationGate.reset()
        nativeDrainState = NativeDrainPolicy.State()
        nativeDrainBeats = 0
        for frame in ready { releaseSlot(frame.slot) }
        ready.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        lowLatencyPacer.reset()
        lock.unlock()
        if on { presentWake.signal() }
        print("render: low latency \(on ? "on" : "off")")
        onSettingsChanged?()
    }
    // `maxLuminance` is the content mastering peak, not the panel peak. PS5 strips
    // static HDR10 SEI and relies on its Adjust HDR wizard; 1000 nits matches the
    // XDR sustained full-screen luminance. Raising it to 4000 would make macOS
    // compress 0-4000 nits into the panel's range and flatten the picture.
    private func configureEDR(_ on: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.metalLayer.wantsExtendedDynamicRangeContent = on
            self.metalLayer.colorspace = CGColorSpace(name: on ? CGColorSpace.itur_2100_PQ : CGColorSpace.sRGB)
            self.metalLayer.edrMetadata = on
                ? CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000, opticalOutputScale: 10000)
                : nil
            print("render: HDR EDR \(on ? "on" : "off") (\(on ? "PQ/Rec.2020, content max 1000 nits" : "SDR/sRGB"))")
        }
    }

    /// `CADisplayLink` only records the request and wakes the dedicated render queue. Drawable
    /// acquisition and Metal encoding happen on `renderQueue`, never on the main run loop.
    @objc private func displayLinkTick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let targetAt = link.targetTimestamp
        Stage0Trace.shared.displayLinkTick(now, timestamp: link.timestamp)
        lock.lock()
        ticks += 1
        renderRequestedAt = now
        renderTargetAt = targetAt
        renderLinkDuration = link.duration > 0 ? link.duration : 1.0 / 60.0
        // Occlusion must not stop presentation: macOS can report `visible=no` while the window is
        // still on screen and the user is actively playing. `allowsNextDrawableTimeout` already
        // bounds a hidden drawable request, so keep draining the live stream.
        let shouldWake = window != nil
        lock.unlock()
        if shouldWake { renderWake.signal() }
    }

    private func renderFromDisplayLink(tickAt: CFTimeInterval, targetAt: CFTimeInterval,
                                       duration: CFTimeInterval) {
        lock.lock()
        guard !renderStop, !renderingPaused, cachedHasWindow else { lock.unlock(); return }
        guard !lowLatency else { lock.unlock(); return }
        // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
        // Pacing reads only the display link's target clock: the present blit after the fact can
        // no longer steal the next beat.
        let interval = max(1.0 / 60.0, duration)
        if !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: interval) {
            if nativeDrainBeats > 0 {
                nativeDrainBeats -= 1
            } else {
                skipThrottle += 1
                lock.unlock()
                return
            }
        }
        guard !ready.isEmpty else {
            skipNoPending += 1
            lock.unlock()
            return
        }
        guard presentInFlight < 3 else {
            lock.unlock()
            return
        }
        var readyFrame = ready.removeFirst()
        presentInFlight += 1
        let backlogAfterPop = ready.count
        lock.unlock()
        readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
        readyPool.markBorrowedByPresent(readyFrame.slot)
        readyFrame.frame.emittedAt = tickAt
        readyFrame.frame.trace.markTick(tickAt)
        readyFrame.frame.trace.markTarget(targetAt)
        readyFrame.frame.trace.markDrawableRequested(CACurrentMediaTime())
        presentLock.lock()
        guard let drawable = metalLayer.nextDrawable() else {
            presentLock.unlock()
            releaseSlot(readyFrame.slot)
            finishPresentReservation()
            lock.lock()
            noDrawable += 1
            lock.unlock()
            return
        }
        readyFrame.frame.trace.markDrawableAcquired(CACurrentMediaTime())
        let rendered = presentReady(readyFrame, drawable: drawable)
        presentLock.unlock()
        lock.lock()
        if rendered {
            presentationGate.notePresented(targetAt: targetAt)
            // Two tiers: two presents at the limit edge, or four presents with one stuck
            // picture. Either one spends a free beat; both reset the streaks.
            let drain = NativeDrainPolicy.update(nativeDrainState, backlogAfterPop: backlogAfterPop)
            nativeDrainState = drain.state
            nativeDrainBeats = drain.drain ? 1 : 0
        } else {
            dropped += 1
        }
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
        let fps = Double(window?.screen?.maximumFramesPerSecond ?? 60)
        lock.lock()
        cachedHasWindow = window != nil
        let oldScale = cachedScale
        cachedScale = scale
        cachedMaxFPS = max(1, fps)
        lock.unlock()
        if metalLayer.contentsScale != scale {
            if oldScale != scale {
                print(String(format: "render: layer contentsScale %.1f -> %.1f (bounds %.0f×%.0f)",
                             oldScale, scale, bounds.width, bounds.height))
            }
            metalLayer.contentsScale = scale
        }
        // Draw exactly at the window's backing-pixel size. The shader performs the one
        // aspect-preserving upscale into this drawable; the compositor must not scale it again.
        let pixelWidth = max(1, Int((bounds.width * scale).rounded()))
        let pixelHeight = max(1, Int((bounds.height * scale).rounded()))
        let size = CGSize(width: pixelWidth, height: pixelHeight)
        lock.lock()
        cachedDrawableSize = (pixelWidth, pixelHeight)
        lock.unlock()
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
            print("render: drawable \(pixelWidth)×\(pixelHeight) (view \(Int(bounds.width))×\(Int(bounds.height)) @\(scale)x)")
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cacheGeometry()
        fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        occlusionPauseWork?.cancel()
        occlusionPauseWork = nil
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
        occlusionPaused = false
        lock.unlock()
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            self?.handleOcclusionChange(window.occlusionState.contains(.visible))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            (NSWorkspace.screensDidSleepNotification, true),
            (NSWorkspace.screensDidWakeNotification, false),
            (NSWorkspace.sessionDidResignActiveNotification, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, false),
        ].map { name, sleeping in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                if name == NSWorkspace.screensDidSleepNotification ||
                    name == NSWorkspace.screensDidWakeNotification {
                    self.screenAsleep = sleeping
                } else {
                    self.sessionInactive = sleeping
                }
                self.updatePauseState()
            }
        }
        handleOcclusionChange(visible)
        guard displayLink == nil else { return }
        let dl = self.displayLink(target: self, selector: #selector(displayLinkTick(_:)))
        dl.preferredFrameRateRange = preferredFrameRateRange()
        dl.add(to: .main, forMode: .common)
        displayLink = dl
        lock.lock()
        dl.isPaused = renderingPaused
        lock.unlock()
    }

    /// Stops submitting EDR frames while the screen is asleep, the session is inactive, or the
    /// window is occluded. The network/decode path stays alive so the PS5 session does not drop.
    private func updatePauseState() {
        lock.lock()
        let paused = (occlusionPaused && !ignoresOcclusion) || screenAsleep || sessionInactive
        let changed = paused != renderingPaused
        renderingPaused = paused
        var discarded: [ReadyFrame] = []
        if paused {
            pending.removeAll(keepingCapacity: true)
            discarded = ready
            ready.removeAll(keepingCapacity: true)
        }
        let visibleNow = viewVisible
        let asleepNow = screenAsleep
        let inactiveNow = sessionInactive
        lock.unlock()
        for frame in discarded { releaseSlot(frame.slot) }
        guard changed else { return }
        displayLink?.isPaused = paused
        if paused {
            CVMetalTextureCacheFlush(textureCache, 0)
            print("render: paused (visible \(visibleNow), screen asleep \(asleepNow), session inactive \(inactiveNow))")
        } else {
            print("render: resumed")
            renderWake.signal()
            preRenderWake.signal()
            presentWake.signal()
        }
    }

    /// A transient `visible=false` happens during Space/full-screen animations; wait one second
    /// before treating the window as truly occluded. Screen sleep/session changes are immediate.
    private func handleOcclusionChange(_ visible: Bool) {
        occlusionPauseWork?.cancel()
        occlusionPauseWork = nil
        guard !visible else {
            lock.lock()
            viewVisible = true
            occlusionPaused = false
            lock.unlock()
            updatePauseState()
            return
        }
        lock.lock()
        viewVisible = false
        lock.unlock()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // The notification can be missed (borderless/overlay windows). Re-read the real
            // window state before committing the delayed pause.
            let reallyVisible = self.window?.occlusionState.contains(.visible) == true
            self.lock.lock()
            self.viewVisible = reallyVisible
            self.occlusionPaused = !reallyVisible
            self.lock.unlock()
            self.updatePauseState()
        }
        occlusionPauseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func preferredFrameRateRange() -> CAFrameRateRange {
        let hz = Float(window?.screen?.maximumFramesPerSecond ?? 60)
        return CAFrameRateRange(minimum: min(60, hz), maximum: hz, preferred: hz)
    }

    override func keyDown(with event: NSEvent) {
        if event.isARepeat { return }
        let cmd = event.modifierFlags.contains(.command)
        switch event.charactersIgnoringModifiers {
        case "d" where !cmd: setCleanup(!cleanup)
        case "v" where !cmd: armFrameDump()
        case "s" where !cmd: onToggleSettings?()
        case "q" where cmd: NSApp.terminate(nil)
        default: onKey?(event.keyCode, true)
        }
    }

    override func keyUp(with event: NSEvent) { onKey?(event.keyCode, false) }

    /// Decoder thread: never blocks on Metal. Copies the picture into the pending queue.
    func submit(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval = CACurrentMediaTime(),
                receivedAt: CFTimeInterval = 0) {
        // Stage 0: one-shot decoded-plane dump, armed by V or --dump-frame.
        FrameDump.captureIfArmed(pixelBuffer)
        let trace = FrameTrace(receivedAt: receivedAt > 0 ? receivedAt : decodeAt,
                               decodedAt: decodeAt)
        Stage0Trace.shared.received(trace.receivedAt)
        enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace)
    }

    private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval, trace: FrameTrace) {
        let now = CACurrentMediaTime()
        trace.markEnqueued(now)
        lock.lock()
        if renderingPaused { lock.unlock(); return }
        lastWatchdogDecodeAt = decodeAt
        lastWatchdogEmitAt = now
        if frameGapSince > 0 {
            let gap = (now - frameGapSince) * 1000
            if gap <= 200 {  // a network/FEC stall is not a display-scheduling gap
                if gap > 30 {
                    maxFrameGapMs = max(maxFrameGapMs, gap)
                    frameGapSamples += 1
                    if frameGapSamples % 60 == 1 {
                        let age = (Date().timeIntervalSince1970 - Input.lastInputAt) * 1000
                        print(String(format: "render: emit gap %.1f ms (max %.1f), input age %.0f ms, queue %d/%d",
                                     gap, maxFrameGapMs, age, pending.count, queueLimit))
                    }
                    Stage0Trace.shared.event(String(format: "emit gap %.1f ms queue %d", gap, pending.count))
                }
            }
        }
        frameGapSince = now
        realAgeSamples.append((now - decodeAt) * 1000)
        if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
        pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
        while pending.count + ready.count > queueLimit {
            if pending.count > 1 {
                pending.removeFirst()
                dropped += 1
            } else if let old = ready.first {
                ready.removeFirst()
                releaseSlot(old.slot)
                dropped += 1
            } else {
                break
            }
        }
        queuePeak = max(queuePeak, pending.count + ready.count)
        preRenderWake.signal()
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
        let failures = [failDescribe, failTexture, failCommandBuffer, failEncoder]
        let readyCount = ready.count
        let available = readyPool.available
        let low = lowLatency
        let hdr = hdrActive
        let lastRecord = lastStats
        let visible = viewVisible
        let noDrawableNow = noDrawable
        let slotState = readyPool.diagnostics()
        let pacerHoldActive = lowLatencyPacer.holdActive(now: now)
        let pacerCommittedAt = lowLatencyPacer.committedAt
        let pacerAgeMs = pacerCommittedAt > 0 ? (now - pacerCommittedAt) * 1000 : 0
        let cbState = lastCBStatus
        let cbError = lastCBError
        let lastProgress = lastPresentProgressAt
        let stalled = low && (readyCount > 0 || (pendingCount > 0 && available == 0))
            && stallWatchdog.shouldForceWake(now: now, lastProgressAt: lastProgress)
        if stalled {
            lastPresentProgressAt = now
            watchdogWakes += 1
        }
        let preInFlight = preRenderInFlight
        let presentInFlightNow = presentInFlight
        lock.unlock()
        if stalled {
            Stage0Trace.shared.event(String(format: "watchdog forced wake ready %d avail %d pending %d cb %d/%d",
                                            readyCount, available, pendingCount, committed, completed))
            print(String(format: "render: watchdog forced wake (ready %d, avail %d, pending %d, cb %d/%d)",
                         readyCount, available, pendingCount, committed, completed))
            presentWake.signal()
            preRenderWake.signal()
            appendWatchdogLog(String(format: "watchdog forced wake ready %d avail %d pending %d cb %d/%d",
                                     readyCount, available, pendingCount, committed, completed))
        }

        let decodeAge = decode > 0 ? now - decode : 0
        let emitAge = emit > 0 ? now - emit : 0
        let recordAge = now - lastRecord
        let line = String(format:
            "heartbeat: record age %.1f s, decode age %.1f s, emit age %.1f s, link ticks %d, taken %d, pending %d, ready %d, avail %d, low %@, hdr %@, inFlight %d/%d, visible %@, cb c/e/x %d/%d/%d, present cb/fb %d/%d, throttle/pending %d/%d, fail d/t/c/e %d/%d/%d/%d, no_drawable %d, slot %@, pacerHold %@, pacerAgeMs %.1f, cbState %@/%@",
            recordAge, decodeAge, emitAge, ticksNow, takenNow, pendingCount,
            readyCount, available, low ? "yes" : "no", hdr ? "yes" : "no",
            preInFlight, presentInFlightNow, visible ? "yes" : "no",
            committed, completed, statusErrors, presents, fallbacks,
            throttled, noPending, failures[0], failures[1], failures[2], failures[3],
            noDrawableNow, slotState, pacerHoldActive ? "yes" : "no", pacerAgeMs, cbState, cbError)
        try? line.write(toFile: TempArtifacts.heartbeatURL.path, atomically: true, encoding: .utf8)
        if recordAge > 1.5 || decodeAge > 0.5 || emitAge > 0.5 || statusErrors > 0 {
            print(line)
        }
        let sample = heartbeatSampler.sample()
        if let baseline = baselineSwapMB {
            baselineSwapMB = min(baseline, sample.swapUsedMB)
        } else {
            baselineSwapMB = sample.swapUsedMB
        }
        if !memoryGuardTripped,
           MemoryGuard.shouldStop(ownMB: sample.memoryMB,
                                  systemFreeMB: sample.systemFreeMB,
                                  swapUsedMB: sample.swapUsedMB,
                                  baselineSwapMB: baselineSwapMB) {
            triggerMemoryEmergency("heartbeat", sample: sample)
        }
    }

    // MARK: - Frame description

    private struct FrameInfo {
        var uniforms: Uniforms
        var isTenBit: Bool
        var isHDR: Bool
    }

    /// Accepts 8-bit and 10-bit bi-planar 4:2:0. P010 stores code values in the high bits of
    /// 16-bit samples; `.r16Unorm`/`.rg16Unorm` divide by 65535, so the shader scales by
    /// 65535/65472 before applying the limited-range offsets.
    private func describe(_ pb: CVPixelBuffer) -> FrameInfo? {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let full: Bool
        let tenBit: Bool
        switch fmt {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            full = false; tenBit = false
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            full = true; tenBit = false
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            full = false; tenBit = true
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            full = true; tenBit = true
        default:
            return nil
        }
        func attachment(_ key: CFString) -> String? {
            CVBufferCopyAttachment(pb, key, nil) as? String
        }
        let matrix = attachment(kCVImageBufferYCbCrMatrixKey)
        let transfer = attachment(kCVImageBufferTransferFunctionKey)
        let isPQ = transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        if isPQ != edrConfigured {
            edrConfigured = isPQ
            lock.lock()
            hdrActive = isPQ
            lock.unlock()
            configureEDR(isPQ)
        }
        // H.264/HEVC 4:2:0 is left-sited by default. The shader assumes centred siting, so a
        // left-sited buffer needs a quarter-texel shift.
        let siting = attachment(kCVImageBufferChromaLocationTopFieldKey)
        let chromaShift: Float = siting == (kCVImageBufferChromaLocation_Left as String) ? 0.25 : 0
        let is2020 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        let is601 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
        let (kr, kb): (Float, Float) = is2020 ? (0.2627, 0.0593) : is601 ? (0.299, 0.114) : (0.2126, 0.0722)
        let kg = 1 - kr - kb

        let maxV: Float = tenBit ? 1023 : 255
        let yOff: Float = full ? 0 : (tenBit ? 64.0 : 16.0) / maxV
        let cOff: Float = (tenBit ? 512.0 : 128.0) / maxV
        let sy: Float = full ? 1 : maxV / (tenBit ? 876.0 : 219.0)
        let sc: Float = full ? 1 : maxV / (tenBit ? 896.0 : 224.0)
        let sampleScale: Float = tenBit ? 65535.0 / 65472.0 : 1
        let m = simd_float3x3(columns: (
            simd_float3(sy, sy, sy),
            simd_float3(0, -2 * (1 - kb) * kb / kg, 2 * (1 - kb)) * sc,
            simd_float3(2 * (1 - kr), -2 * (1 - kr) * kr / kg, 0) * sc))
        return FrameInfo(
            uniforms: Uniforms(m: m, offset: simd_float3(yOff, cOff, cOff),
                               chroma: simd_float4(chromaShift, 0, 0, 0), scale: sampleScale),
            isTenBit: tenBit, isHDR: isPQ)
    }

    // MARK: - Drawing

    /// Pre-render: decoded planes -> Artifact clean-up -> colour conversion into a 1080p
    /// intermediate, then one Catmull-Rom scale into the ready texture. The display link only
    /// blits that texture to the drawable.
    private func preRender(frame: QueuedFrame, slot: ReadyTexturePool.Slot,
                           out: (width: Int, height: Int)) -> ReadyFrame? {
        let pb = frame.buffer
        let submittedAt = frame.submittedAt
        frame.trace.markRenderStarted(CACurrentMediaTime())
        lock.lock()
        taken += 1
        let cleaning = cleanup
        lock.unlock()
        guard let info = describe(pb) else {
            if !warnedFormat {
                warnedFormat = true
                print("render: unsupported pixel format \(CVPixelBufferGetPixelFormatType(pb))")
            }
            lock.lock()
            failDescribe += 1
            lock.unlock()
            return nil
        }

        let srcW = CVPixelBufferGetWidth(pb), srcH = CVPixelBufferGetHeight(pb)
        let tenBit = info.isTenBit
        let lumaFormat: MTLPixelFormat = tenBit ? .r16Unorm : .r8Unorm
        let chromaFormat: MTLPixelFormat = tenBit ? .rg16Unorm : .rg8Unorm
        let cacheNow = CACurrentMediaTime()
        if cacheNow - lastTextureCacheFlush >= 1 {
            lastTextureCacheFlush = cacheNow
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        var lumaRef: CVMetalTexture?, chromaRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, pb, nil, lumaFormat, srcW, srcH, 0, &lumaRef)
        CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, pb, nil, chromaFormat, srcW / 2, srcH / 2, 1, &chromaRef)
        guard let lumaRef, let chromaRef,
              let decodedLuma = CVMetalTextureGetTexture(lumaRef),
              let decodedChroma = CVMetalTextureGetTexture(chromaRef)
        else {
            lock.lock()
            failTexture += 1
            lock.unlock()
            return nil
        }
        var luma = decodedLuma, chroma = decodedChroma
        guard let cb = queue.makeCommandBuffer() else {
            lock.lock()
            failCommandBuffer += 1
            lock.unlock()
            return nil
        }

        // Clean-up runs first, on the decoded planes, so it never works on already-converted RGB.
        var cleaned = false
        let useCleaner = cleaning && !info.isTenBit
        if useCleaner {
            if let (l, c) = cleaner?.encode(cb, luma: luma, chroma: chroma, bits: 8) {
                (luma, chroma) = (l, c)
                cleaned = true
            } else if cleaner == nil, !warnedCleaner {
                warnedCleaner = true
                print("render: artifact clean-up unavailable; presenting the decoded planes")
            }
        }

        let presentDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: srcW, height: srcH, mipmapped: false)
        presentDesc.usage = [.renderTarget, .shaderRead]
        presentDesc.storageMode = .private
        if presentTexture?.width != srcW || presentTexture?.height != srcH {
            presentTexture = device.makeTexture(descriptor: presentDesc)
        }
        guard let presentTexture else {
            lock.lock()
            failTexture += 1
            lock.unlock()
            return nil
        }

        // Pass 1: YCbCr -> encoded RGB at the stream's native 1080p.
        let decodePass = MTLRenderPassDescriptor()
        decodePass.colorAttachments[0].texture = presentTexture
        decodePass.colorAttachments[0].loadAction = .clear
        decodePass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        decodePass.colorAttachments[0].storeAction = .store
        guard let decodeEncoder = cb.makeRenderCommandEncoder(descriptor: decodePass) else {
            lock.lock()
            failEncoder += 1
            lock.unlock()
            return nil
        }
        var uniforms = info.uniforms
        decodeEncoder.setRenderPipelineState(pipeline)
        decodeEncoder.setFragmentTexture(luma, index: 0)
        decodeEncoder.setFragmentTexture(chroma, index: 1)
        decodeEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        decodeEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        decodeEncoder.endEncoding()

        // Pass 2: exactly one high-quality scale into the ready texture, letterboxed to 16:9.
        let outW = out.width, outH = out.height
        var viewW = outW
        var viewH = Int(Double(outW) * Double(srcH) / Double(srcW))
        if viewH > outH {
            viewH = outH
            viewW = Int(Double(outH) * Double(srcW) / Double(srcH))
        }
        let originX = (outW - viewW) / 2
        let originY = (outH - viewH) / 2
        let presentPass = MTLRenderPassDescriptor()
        presentPass.colorAttachments[0].texture = slot.texture
        presentPass.colorAttachments[0].loadAction = .clear
        presentPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        presentPass.colorAttachments[0].storeAction = .store
        guard let presentEncoder = cb.makeRenderCommandEncoder(descriptor: presentPass) else {
            lock.lock()
            failEncoder += 1
            lock.unlock()
            return nil
        }
        presentEncoder.setViewport(MTLViewport(
            originX: Double(originX), originY: Double(originY),
            width: Double(viewW), height: Double(viewH), znear: 0, zfar: 1))
        presentEncoder.setRenderPipelineState(presentPipeline)
        presentEncoder.setFragmentTexture(presentTexture, index: 0)
        presentEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        presentEncoder.endEncoding()
        let outSize = (outW, outH)

        let mode = "native \(srcH)p60 \(info.isHDR ? "HDR10" : "SDR")" + (cleaned ? " clean" : "") + " · Catmull-Rom"
        cb.addCompletedHandler { [weak self] cb in
            _ = (lumaRef, chromaRef, pb)  // keep the source frame alive until the GPU is done with it
            let gpuStart = cb.gpuStartTime
            let gpuEnd = cb.gpuEndTime
            // The pre-render latency is decode -> GPU end; presentReady records its own gpu→pres
            // from the blit command buffer.
            let readyAt = gpuEnd > 0 ? gpuEnd : CACurrentMediaTime()
            let ms = gpuEnd > 0 && gpuStart > 0 ? (gpuEnd - gpuStart) * 1000 : 0
            let latency = (readyAt - submittedAt) * 1000
            if let self {
                self.lock.lock()
                self.cbCompleted += 1
                self.preRenderInFlight = max(0, self.preRenderInFlight - 1)
                self.lastCBStatus = String(describing: cb.status)
                self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
                if cb.status != .completed { self.cbStatusErrors += 1 }
                self.lock.unlock()
                self.preRenderWake.signal()
            }
            self?.telemetryQueue.async { [weak self] in
                self?.record(gpuMs: ms, latencyMs: latency, mode: mode,
                             src: (srcW, srcH), out: outSize)
            }
        }
        lock.lock()
        preRenderInFlight += 1
        cbCommitted += 1
        lock.unlock()
        readyPool.markInFlightPreRender(slot)
        frame.trace.markCommitted(CACurrentMediaTime())
        cb.commit()
        return ReadyFrame(frame: frame, slot: slot, out: (width: outW, height: outH),
                          view: (x: originX, y: originY, width: viewW, height: viewH))
    }

    private func presentReady(_ ready: ReadyFrame, drawable: CAMetalDrawable) -> Bool {
        guard drawable.texture.width == ready.out.width,
              drawable.texture.height == ready.out.height else {
            releaseSlot(ready.slot)
            finishPresentReservation()
            return false
        }
        guard let cb = queue.makeCommandBuffer() else {
            lock.lock()
            failCommandBuffer += 1
            lock.unlock()
            releaseSlot(ready.slot)
            finishPresentReservation()
            return false
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = cb.makeRenderCommandEncoder(descriptor: pass) else {
            lock.lock()
            failEncoder += 1
            lock.unlock()
            releaseSlot(ready.slot)
            finishPresentReservation()
            return false
        }
        encoder.setViewport(MTLViewport(
            originX: 0, originY: 0,
            width: Double(ready.out.width), height: Double(ready.out.height),
            znear: 0, zfar: 1))
        encoder.setRenderPipelineState(copyPipeline)
        encoder.setFragmentTexture(ready.slot.texture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        let frame = ready.frame
        lock.lock()
        let targetHz = cachedMaxFPS
        lock.unlock()
        let squeezeThresholdMs = 1000.0 / max(1, targetHz) * 0.5
        drawable.addPresentedHandler { [weak self] d in
            let raw = d.presentedTime
            let fallback = raw <= 0
            let at = fallback ? CACurrentMediaTime() : raw
            frame.trace.markPresented(at, valid: !fallback)
            self?.telemetryQueue.async { [weak self] in
                guard let self, at > 0 else { return }
                self.lock.lock()
                self.presCallbacks += 1
                if fallback {
                    self.presTimeZeroFallbacks += 1
                    Stage0Trace.shared.presentFallback()
                }
                if self.lastPresentSampleAt > 0 {
                    let gap = (at - self.lastPresentSampleAt) * 1000
                    if gap > 25 {
                        Stage0Trace.shared.event(String(format: "present gap %.1f ms", gap))
                    }
                    if gap > 35 {
                        Stage0Trace.shared.dumpIfStalled("present gap")
                    }
                    if gap > 0 && gap < 1000 {
                        if self.presentGapSamples.count >= Self.percentileCapacity {
                            self.presentGapSamples.removeFirst()
                        }
                        self.presentGapSamples.append(gap)
                        if self.hudFrameTimes.count >= 60 { self.hudFrameTimes.removeFirst() }
                        self.hudFrameTimes.append(gap)
                        // At 120 Hz an 8.3 ms gap is the normal beat, not a squeeze.
                        if gap < squeezeThresholdMs { self.squeezedPresents += 1 }
                    }
                }
                self.lastPresentSampleAt = at
                self.lock.unlock()
            }
        }
        readyPool.markInFlightPresent(ready.slot)
        cb.addCompletedHandler { [weak self] cb in
            let end = cb.gpuEndTime > 0 ? cb.gpuEndTime : CACurrentMediaTime()
            let start = cb.gpuStartTime > 0 ? cb.gpuStartTime : end
            frame.trace.markGPU(start: start, end: end)
            if let self {
                self.lock.lock()
                self.lastCBStatus = String(describing: cb.status)
                self.cbCompleted += 1
                self.presentInFlight = max(0, self.presentInFlight - 1)
                let low = self.lowLatency
                if cb.status != .completed { self.cbStatusErrors += 1 }
                self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
                self.lock.unlock()
                if low { self.presentWake.signal() }
            }
            self?.releaseSlot(ready.slot)
        }
        cb.present(drawable)
        frame.trace.markPresentCommitted(CACurrentMediaTime())
        lock.lock()
        cbCommitted += 1
        lastPresentProgressAt = CACurrentMediaTime()
        lock.unlock()
        cb.commit()
        return true
    }

    private func finishPresentReservation() {
        lock.lock()
        presentInFlight = max(0, presentInFlight - 1)
        let low = lowLatency
        lock.unlock()
        if low { presentWake.signal() }
    }
    private func releaseSlot(_ slot: ReadyTexturePool.Slot) {
        readyPool.giveBack(slot)
        preRenderWake.signal()
    }
    private func appendWatchdogLog(_ text: String) {
        let path = NSHomeDirectory() + "/Library/Logs/PS5Stream-watchdog.log"
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: path),
           let size = attrs[.size] as? NSNumber, size.intValue > 1_000_000 {
            try? fm.removeItem(atPath: path)
        }
        let entry = "\(Date().ISO8601Format()) \(text)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(entry.utf8))
            try? handle.close()
        } else {
            try? entry.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// Called from the independent heartbeat or the kernel pressure source. It must not depend on
    /// GPU completion callbacks, because those are exactly what stops during a compositor stall.
    private func triggerMemoryEmergency(_ reason: String, sample: PerformanceSample?) {
        lock.lock()
        guard !memoryGuardTripped else { lock.unlock(); return }
        memoryGuardTripped = true
        renderStop = true
        pending.removeAll(keepingCapacity: true)
        ready.removeAll(keepingCapacity: true)
        lock.unlock()
        CVMetalTextureCacheFlush(textureCache, 0)
        if let sample {
            print(String(format: "render: MEMORY EMERGENCY %@: own %.0f MB, free %.0f MB, swap %.0f MB",
                         reason, sample.memoryMB, sample.systemFreeMB, sample.swapUsedMB))
        } else {
            print("render: MEMORY EMERGENCY \(reason)")
        }
        Stage0Trace.shared.event("memory emergency \(reason)")
        DispatchQueue.main.async { [weak self] in
            self?.metalLayer.wantsExtendedDynamicRangeContent = false
            self?.onMemoryPressure?()
        }
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 1.5) {
            fflush(stdout)
            fflush(stderr)
            _exit(70)
        }
    }

    private func percentilePair(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "—" }
        let sorted = values.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        return String(format: "%.1f/%.1f", p50, p95)
    }

    private func record(gpuMs: Double, latencyMs: Double, mode: String,
                        src: (Int, Int), out: (Int, Int)) {
        presented += 1
        gpuMsSum += gpuMs
        latencySamples.append(latencyMs)
        let now = CACurrentMediaTime()
        let dt = now - lastStats
        guard dt >= 1 else { return }
        // Once per second, never from renderFrame(): takeInterval() sorts its window and clears
        // every counter, so calling it per frame erased the network and decode telemetry.
        let extra = extraStats?(dt) ?? ""
        let clock = String(Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()))
        lock.lock()
        let got = received, skipped = dropped, peak = queuePeak
        let realAge = percentilePair(realAgeSamples)
        let presentGap = percentilePair(presentGapSamples)
        let squeezed = squeezedPresents
        received = 0
        dropped = 0
        realAgeSamples.removeAll(keepingCapacity: true)
        presentGapSamples.removeAll(keepingCapacity: true)
        squeezedPresents = 0
        queuePeak = pending.count
        let sorted = latencySamples.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let noPendingNow = skipNoPending
        let throttleNow = skipThrottle
        let presentCallbacksNow = presCallbacks
        let shownFPS = Double(max(0, presentCallbacksNow - lastPresentCallbacksSample)) / dt
        lastPresentCallbacksSample = presentCallbacksNow
        let modeName = lowLatency ? "Low latency" : "VSync"
        let hdr = hdrActive
        let pacerHoldNow = pacerHolds
        let pacerHoldDelta = pacerHoldNow - lastPacerHoldSample
        lastPacerHoldSample = pacerHoldNow
        let gpuAverage = gpuMsSum / Double(max(presented, 1))
        let graph = hudFrameTimes
        lock.unlock()
        var line = clock + " " + mode + " | " + String(
            format: "%dx%d -> %dx%d | in %.0f fps, shown %.0f fps, skipped %d | GPU %.2f ms | latency p50 %.0f ms p95 %.0f ms | queue peak %d",
            src.0, src.1, out.0, out.1,
            Double(got) / dt, shownFPS, skipped, gpuAverage, p50, p95, peak)
        // Present-to-present spacing is the picture's own cadence.
        line += String(format: " | real age %@ ms | present gap %@ ms, squeeze %d", realAge, presentGap, squeezed)
        line += String(format: " | no_pend %d, throttle %d",
                       noPendingNow - lastNoPendingSample, throttleNow - lastThrottleSample)
        lastNoPendingSample = noPendingNow
        lastThrottleSample = throttleNow
        line += String(format: " | pacer_hold %d", pacerHoldDelta)
        line += " | " + Stage0Trace.shared.summary()
        if !extra.isEmpty { line += " | " + extra }
        let perf = performanceSampler.sample()
        let screenLatency = Stage0Trace.shared.latencyPair()
        let metrics = HUDMetrics(
            chip: PerformanceSampler.chipName,
            resolution: "1920×1080",
            refreshHz: Int(cachedMaxFPS.rounded()),
            fps: shownFPS,
            gpuMs: gpuAverage,
            gpuPercent: perf.gpuPercent,
            latencyP50: screenLatency.p50,
            latencyP95: screenLatency.p95,
            cpuPercent: perf.cpuPercent,
            memoryMB: perf.memoryMB,
            systemFreeMB: perf.systemFreeMB,
            swapUsedMB: perf.swapUsedMB,
            frameMs: graph.last ?? (1000 / max(shownFPS, 1)),
            frameTimes: graph,
            latencyMode: modeName,
            hdr: hdr)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.title = line
            self.onHUDMetrics?(metrics)
            self.onSettingsChanged?()
        }
        print(line)
        presented = 0
        gpuMsSum = 0
        latencySamples.removeAll(keepingCapacity: true)
        lock.lock()
        lastStats = now
        lock.unlock()
    }
}

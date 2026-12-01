// Renders decoded 4:2:0 YCbCr (8-bit SDR or 10-bit HDR10) through artifact clean-up and colour
// conversion, then scales it once: Catmull-Rom, or EASU + luma RCAS at 1440p/2160p. The layer
// never rescales the finished image, so the window server does not add a second blur.
//
// Artifact clean-up (D or the settings panel) runs on the decoded planes before conversion: a
// two-scale, edge-protected deband that hides the 8-bit stream's blocky gradients.

import AppKit
import CoreVideo
import FramePlanning
import RenderShaders
import Metal
import QuartzCore
import MetalFX
import Darwin

private let shaderSource = renderShaderSource + clearShaderSource

private struct Uniforms {
    var m: simd_float3x3
    var offset: simd_float3
    var chroma = simd_float4(0, 0, 0, 0)
    var scale: Float = 1
}

private struct ClearUniforms {
    var m: simd_float3x3
    var offset: simd_float3
    var chroma: simd_float4
    var scale: Float
    var hdr: Float
    var cleanup: Float
}
private struct ClearScaleUniforms {
    var hdr: Float
}

enum UpscalingMode: String {
    case off
    case crisp
    case clear
}
enum TargetResolution: String {
    case p1440
    case p2160

    var size: (width: Int, height: Int) {
        switch self {
        case .p1440: return (2560, 1440)
        case .p2160: return (3840, 2160)
        }
    }

    /// Standard raster target. Display adaptation happens only in presentReady, so the
    /// upscaler always works on an exact 2560×1440 or 3840×2160 grid (2.0× from 1080p).
    func outputSize(for drawable: (width: Int, height: Int)) -> (width: Int, height: Int) {
        _ = drawable
        return size
    }

    var label: String {
        switch self {
        case .p1440: return "1440p"
        case .p2160: return "4K"
        }
    }
}

private struct RcasUniforms {
    var sharpness: Float
    var hdr: Float
}
private struct FitUniforms {
    var sharpness: Float
    var hdr: Float
    var headroom: Float = 1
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
    private lazy var jincLut: MTLBuffer = Self.makeJincLut(device)
    private lazy var sdrTransferLut = Self.makeTransferLut(device, hdr: false)
    private lazy var sdrForwardLut = Self.makeSDRForwardLut(device)

    private lazy var queue = device.makeCommandQueue()!
    private let metalLayer = CAMetalLayer()
    private var presentTexture: MTLTexture?
    private var textureCache: CVMetalTextureCache!
    private var pipeline: MTLRenderPipelineState!
    private var presentPipeline: MTLRenderPipelineState!
    private var fitPipeline: MTLRenderPipelineState!
    private var fitPipelineHDR: MTLRenderPipelineState!
    private var clearPipeline: MTLRenderPipelineState!
    private var clearPipelineEncoded: MTLRenderPipelineState!
    private var spatialScaler: MTLFXSpatialScaler?
    private var spatialKey = ""
    private let clearSpatialEnabled = {
        let value = (ProcessInfo.processInfo.environment["PS5STREAM_CLEAR_BACKEND"] ?? "ewa").lowercased()
        return value == "metal" || value == "spatial"
    }()
    private var ewaSDRPipeline: MTLRenderPipelineState!
    private var ewaPipeline: MTLRenderPipelineState!
    private var lanczosVPipeline: MTLRenderPipelineState!
    private var copyPipeline: MTLRenderPipelineState!
    private var copyPipelineHDR: MTLRenderPipelineState!
    private var easuPipeline: MTLRenderPipelineState!
    private var rcasPipeline: MTLRenderPipelineState!
    private var easuTexture: MTLTexture?
    private var horizontalTexture: MTLTexture?
    private var lanczosTexture: MTLTexture?
    private(set) var upscalingMode: UpscalingMode = UpscalingMode(
        rawValue: UserDefaults.standard.string(forKey: "upscalingMode") ?? "") ?? .clear
    private(set) var targetResolution: TargetResolution = TargetResolution(
        rawValue: UserDefaults.standard.string(forKey: "targetResolution") ?? "") ?? .p2160
    private(set) var sharpness: Double = {
        guard let n = UserDefaults.standard.object(forKey: "rcasSharpness") as? NSNumber else { return 0.50 }
        return min(max(n.doubleValue, 0), 1)
    }()
    private var settingsGeneration = 0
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
    private var cachedBounds: (width: Double, height: Double) = (0, 0)
    private var cachedBackingScale: Double = 2
    private var cachedLayerContentsScale: Double = 2
    private var cachedLayerDrawableSize: (width: Int, height: Int) = (0, 0)
    private var warnedFormat = false
    private var warnedCleaner = false
    private var edrConfigured: Bool?
    private var hdrActive = false
    private var cachedEDRHeadroom: Float = 1

    private var loggedFitParams = false
    private static let hdrWarningLock = NSLock()
    private static var warnedHDRMatrix = false
    private static var loggedEDRHeadroom = false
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
        let mode: UpscalingMode
    }
    /// Decoded frames waiting for a screen refresh. Wi-Fi delivers frames in bursts, so keeping
    /// only the newest one threw away the first of every pair; a short queue shows both on
    /// successive refreshes instead. Capped so a slow display can't build up latency.
    private var pending: [QueuedFrame] = []
    private var isFrameGenerationActive: Bool {
        FrameGenerationPlan.isActive(enabled: frameGeneration, refreshHz: cachedMaxFPS)
    }
    private var queueLimit: Int {
        FrameGenerationPlan.queueLimit(frameGenerationActive: isFrameGenerationActive)
    }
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
    private let frameInterpolator = FrameInterpolator()
    private(set) var frameGeneration = ProcessInfo.processInfo.environment["PS5STREAM_FRAME_GENERATION"] == "1"
        || UserDefaults.standard.bool(forKey: "frameGeneration")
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
        readyPool = ReadyTexturePool(device: device, capacity: 3)
        super.init(frame: frame)
        frameInterpolator.onOutput = { [weak self] output in
            self?.enqueueInterpolated(output)
        }
        frameInterpolator.onRealOnly = { [weak self] pixelBuffer, pts, receivedAt in
            guard let self else { return }
            self.lock.lock()
            let generationActive = self.isFrameGenerationActive
            self.lock.unlock()
            let trace = FrameTrace(receivedAt: receivedAt, decodedAt: pts.seconds)
            let count = FrameGenerationPlan.realOnlyOutputCount(
                frameGenerationActive: generationActive)
            for _ in 0..<count {
                self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
            }
        }
        if frameGeneration { _ = frameInterpolator.start() }
        let cacheAttributes: [CFString: Any] = [
            kCVMetalTextureCacheMaximumTextureAgeKey: 0.5
        ]
        CVMetalTextureCacheCreate(nil, cacheAttributes as CFDictionary, device, nil, &textureCache)

        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        print("render: pixel format bgra8")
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
        pd.colorAttachments[0].pixelFormat = .rgba16Float
        pipeline = try! device.makeRenderPipelineState(descriptor: pd)
        let ppd = MTLRenderPipelineDescriptor()
        ppd.vertexFunction = lib.makeFunction(name: "vmain")
        ppd.fragmentFunction = lib.makeFunction(name: "pfrag")
        ppd.colorAttachments[0].pixelFormat = .rgba16Float
        presentPipeline = try! device.makeRenderPipelineState(descriptor: ppd)
        ppd.fragmentFunction = lib.makeFunction(name: "fitfrag")
        let fitsdr = MTLRenderPipelineDescriptor()
        fitsdr.vertexFunction = lib.makeFunction(name: "vmain")
        fitsdr.fragmentFunction = lib.makeFunction(name: "fitfrag")
        fitsdr.colorAttachments[0].pixelFormat = .bgra8Unorm
        fitPipeline = try! device.makeRenderPipelineState(descriptor: fitsdr)
        let fithdr = MTLRenderPipelineDescriptor()
        fithdr.vertexFunction = lib.makeFunction(name: "vmain")
        fithdr.fragmentFunction = lib.makeFunction(name: "fitfrag")
        fithdr.colorAttachments[0].pixelFormat = .rgba16Float
        fitPipelineHDR = try! device.makeRenderPipelineState(descriptor: fithdr)
        let clpd = MTLRenderPipelineDescriptor()
        clpd.vertexFunction = lib.makeFunction(name: "vmain")
        clpd.fragmentFunction = lib.makeFunction(name: "clearfrag")
        clpd.colorAttachments[0].pixelFormat = .rgba16Float
        clearPipeline = try! device.makeRenderPipelineState(descriptor: clpd)
        let cepd = MTLRenderPipelineDescriptor()
        cepd.vertexFunction = lib.makeFunction(name: "vmain")
        cepd.fragmentFunction = lib.makeFunction(name: "clearfragEncoded")
        cepd.colorAttachments[0].pixelFormat = .rgba16Float
        clearPipelineEncoded = try! device.makeRenderPipelineState(descriptor: cepd)
        let ewpd = MTLRenderPipelineDescriptor()
        ewpd.vertexFunction = lib.makeFunction(name: "vmain")
        ewpd.fragmentFunction = lib.makeFunction(name: "ewaLanczos")
        ewpd.colorAttachments[0].pixelFormat = .rgba16Float
        let esdrpd = MTLRenderPipelineDescriptor()
        esdrpd.vertexFunction = lib.makeFunction(name: "vmain")
        esdrpd.fragmentFunction = lib.makeFunction(name: "ewaLanczos")
        esdrpd.colorAttachments[0].pixelFormat = .rgba16Float
        ewaSDRPipeline = try! device.makeRenderPipelineState(descriptor: esdrpd)
        ewaPipeline = try! device.makeRenderPipelineState(descriptor: ewpd)
        let lvpd = MTLRenderPipelineDescriptor()
        lvpd.vertexFunction = lib.makeFunction(name: "vmain")
        lvpd.fragmentFunction = lib.makeFunction(name: "lanczosVfrag")
        lvpd.colorAttachments[0].pixelFormat = .rgba16Float
        lanczosVPipeline = try! device.makeRenderPipelineState(descriptor: lvpd)
        let cpd = MTLRenderPipelineDescriptor()
        cpd.vertexFunction = lib.makeFunction(name: "vmain")
        cpd.fragmentFunction = lib.makeFunction(name: "copyfrag")
        cpd.colorAttachments[0].pixelFormat = .bgra8Unorm
        copyPipeline = try! device.makeRenderPipelineState(descriptor: cpd)
        let chdr = MTLRenderPipelineDescriptor()
        chdr.vertexFunction = lib.makeFunction(name: "vmain")
        chdr.fragmentFunction = lib.makeFunction(name: "copyfragHDR")
        chdr.colorAttachments[0].pixelFormat = .rgba16Float
        copyPipelineHDR = try! device.makeRenderPipelineState(descriptor: chdr)
        let epd = MTLRenderPipelineDescriptor()
        epd.vertexFunction = lib.makeFunction(name: "vmain")
        epd.fragmentFunction = lib.makeFunction(name: "easu")
        epd.colorAttachments[0].pixelFormat = .rgba16Float
        easuPipeline = try! device.makeRenderPipelineState(descriptor: epd)
        let rpd = MTLRenderPipelineDescriptor()
        rpd.vertexFunction = lib.makeFunction(name: "vmain")
        rpd.fragmentFunction = lib.makeFunction(name: "rcas")
        rpd.colorAttachments[0].pixelFormat = .rgba16Float
        rcasPipeline = try! device.makeRenderPipelineState(descriptor: rpd)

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
                    let mode = self.upscalingMode
                    let resolution = self.targetResolution.outputSize(for: self.cachedDrawableSize)
                    let out = mode == .off ? self.cachedDrawableSize : resolution
                    let hdr = self.hdrActive
                    let generation = self.settingsGeneration
                    let can = self.cachedHasWindow
                    let paused = self.renderingPaused
                    self.lock.unlock()
                    guard can, hasPending, !paused, out.width > 0, out.height > 0 else { return }
                    self.lock.lock()
                    let readyDepth = self.ready.count
                    let tooMany = self.preRenderInFlight >= 2
                    let generationActive = self.isFrameGenerationActive
                    self.lock.unlock()
                    let maxReadyDepth = generationActive ? 2 : 1
                    guard readyDepth < maxReadyDepth, !tooMany else { return }
                    let poolFormat: MTLPixelFormat = .rgba16Float
                    guard self.readyPool.ensure(width: out.width, height: out.height,
                                                format: poolFormat),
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
                    if let readyFrame = self.preRender(frame: frame, slot: slot, out: out, mode: mode) {
                        self.lock.lock()
                        guard generation == self.settingsGeneration else {
                            self.lock.unlock()
                            self.releaseSlot(slot)
                            return
                        }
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
                    let generationActive = self.isFrameGenerationActive
                    self.lock.unlock()
                    guard low, !paused, !generationActive else { return }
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
                guard lowLatency, !renderingPaused, !isFrameGenerationActive, !ready.isEmpty else {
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

    func setFrameGeneration(_ on: Bool) {
        lock.lock()
        guard on != frameGeneration else { lock.unlock(); return }
        lock.unlock()
        if on {
            guard frameInterpolator.start() else {
                DispatchQueue.main.async { [weak self] in self?.onSettingsChanged?() }
                return
            }
        } else {
            frameInterpolator.stop()
        }
        lock.lock()
        frameGeneration = on
        lock.unlock()
        UserDefaults.standard.set(on, forKey: "frameGeneration")
        resetPipelineState()
        print("render: frame generation \(on ? "on · 60→120 FPS" : "off")")
        onSettingsChanged?()
    }
    func setUpscaling(_ on: Bool) {
        setUpscalingMode(on ? .clear : .off)
    }

    func setUpscalingMode(_ mode: UpscalingMode) {
        lock.lock()
        guard mode != upscalingMode else { lock.unlock(); return }
        upscalingMode = mode
        lock.unlock()
        UserDefaults.standard.set(mode.rawValue, forKey: "upscalingMode")
        resetPipelineState()
        print("render: upscaling \(mode.rawValue)")
        onSettingsChanged?()
    }

    func setTargetResolution(_ resolution: TargetResolution) {
        lock.lock()
        guard resolution != targetResolution else { lock.unlock(); return }
        targetResolution = resolution
        let active = upscalingMode != .off
        lock.unlock()
        UserDefaults.standard.set(resolution.rawValue, forKey: "targetResolution")
        if active { resetPipelineState() }
        print("render: target resolution \(resolution.label)")
        onSettingsChanged?()
    }

    func setSharpness(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        lock.lock()
        guard clamped != sharpness else { lock.unlock(); return }
        sharpness = clamped
        lock.unlock()
        UserDefaults.standard.set(clamped, forKey: "rcasSharpness")
        print(String(format: "render: RCAS sharpness %.2f", clamped))
        onSettingsChanged?()
    }

    private func resetPipelineState() {
        lock.lock()
        settingsGeneration += 1
        presentationGate.reset()
        nativeDrainState = NativeDrainPolicy.State()
        nativeDrainBeats = 0
        let discarded = ready
        ready.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        lowLatencyPacer.reset()
        easuTexture = nil
        spatialScaler = nil
        spatialKey = ""
        lock.unlock()
        for frame in discarded { releaseSlot(frame.slot) }
        preRenderWake.signal()
        presentWake.signal()
    }
    // HDR10 metadata follows Apple's system tone-mapping contract: 1.0 = 100 nits,
    // maxLuminance 1000 fixed so only one variable changes during this investigation.
    private func refreshEDRHeadroom(forceLog: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refreshEDRHeadroom(forceLog: forceLog) }
            return
        }
        let screen = window?.screen ?? NSScreen.main
        let currentHeadroom = max(Double(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1), 1)
        let potentialHeadroom = max(Double(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1), 1)
        let headroom = currentHeadroom
        lock.lock()
        cachedEDRHeadroom = Float(headroom)
        lock.unlock()

        Self.hdrWarningLock.lock()
        if headroom > 1 {
            if !Self.loggedEDRHeadroom {
                Self.loggedEDRHeadroom = true
                print(String(format: "render: EDR headroom current=%.3f potential=%.3f screen=%@",
                             currentHeadroom, potentialHeadroom, screen?.localizedName ?? "none"))
            }
        } else if forceLog && !Self.loggedEDRHeadroom {
            print(String(format: "render: HDR edrHeadroom %.3f (screen=%@, EDR not active yet)",
                         headroom, screen?.localizedName ?? "none"))
        }
        Self.hdrWarningLock.unlock()
    }



    private func configureEDR(_ on: Bool) {
        let apply = {
            let format: MTLPixelFormat = on ? .rgba16Float : .bgra8Unorm
            if self.metalLayer.pixelFormat != format { self.metalLayer.pixelFormat = format }
            self.metalLayer.wantsExtendedDynamicRangeContent = on
            self.metalLayer.colorspace = CGColorSpace(name: on
                ? CGColorSpace.extendedLinearITUR_2020
                : CGColorSpace.sRGB)
            self.metalLayer.edrMetadata = on
                ? CAEDRMetadata.hdr10(minLuminance: 0.005,
                                      maxLuminance: 1000,
                                      opticalOutputScale: 100)
                : nil
            self.cacheGeometry()
            print(String(format: "render: configureEDR on=%d bounds=%.0fx%.0f backing=%.2f contentsScale=%.1f drawable=%.0fx%.0f",
                         on ? 1 : 0, self.bounds.width, self.bounds.height,
                         self.window?.backingScaleFactor ?? 2,
                         self.metalLayer.contentsScale,
                         self.metalLayer.drawableSize.width, self.metalLayer.drawableSize.height))
            self.refreshEDRHeadroom(forceLog: on)
            print("render: HDR EDR \(on ? "on (extendedLinearITUR_2020, HDR10 metadata min=0.005 max=1000 opticalOutputScale=100)" : "off (SDR/sRGB)")")
            if on {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.refreshEDRHeadroom()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.refreshEDRHeadroom()
                }
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.sync(execute: apply)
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
        guard !lowLatency || isFrameGenerationActive else { lock.unlock(); return }
        // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
        // Pacing reads only the display link's target clock: the present blit after the fact can
        // no longer steal the next beat.
        let interval = isFrameGenerationActive
            ? FrameGenerationPlan.frameGenerationInterval(refreshHz: cachedMaxFPS)
            : FrameGenerationPlan.normalVSyncInterval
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
        let screen = window?.screen ?? NSScreen.main
        let scale = window?.backingScaleFactor ?? 2
        let fps = Double(screen?.maximumFramesPerSecond ?? 60)
        let headroom = max(Double(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1), 1)
        lock.lock()
        cachedHasWindow = window != nil
        let oldScale = cachedScale
        cachedScale = scale
        cachedMaxFPS = max(1, fps)
        cachedEDRHeadroom = Float(headroom)
        cachedBounds = (Double(bounds.width), Double(bounds.height))
        cachedBackingScale = scale
        lock.unlock()

        let oldLayerContentsScale = metalLayer.contentsScale
        let oldDrawable = metalLayer.drawableSize
        metalLayer.contentsScale = scale
        let pixelWidth = max(1, Int((bounds.width * scale).rounded()))
        let pixelHeight = max(1, Int((bounds.height * scale).rounded()))
        let size = CGSize(width: pixelWidth, height: pixelHeight)
        metalLayer.drawableSize = size
        lock.lock()
        cachedDrawableSize = (pixelWidth, pixelHeight)
        cachedLayerContentsScale = Double(metalLayer.contentsScale)
        cachedLayerDrawableSize = (Int(metalLayer.drawableSize.width.rounded()),
                                   Int(metalLayer.drawableSize.height.rounded()))
        lock.unlock()
        if oldScale != scale || abs(oldDrawable.width - size.width) > 1 || abs(oldDrawable.height - size.height) > 1 {
            print(String(format: "render: geometry bounds=%.0fx%.0f backing=%.2f contentsScale %.1f -> %.1f drawable=%.0fx%.0f -> %.0fx%.0f",
                         bounds.width, bounds.height, scale,
                         oldLayerContentsScale, metalLayer.contentsScale,
                         oldDrawable.width, oldDrawable.height, size.width, size.height))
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
        lock.lock()
        let useInterpolation = isFrameGenerationActive
        lock.unlock()
        if useInterpolation, frameInterpolator.canAccept(pixelBuffer) {
            frameInterpolator.submit(pixelBuffer, decodedAt: decodeAt,
                                     receivedAt: receivedAt > 0 ? receivedAt : decodeAt)
            return
        }
        enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace)
    }

    private func enqueueInterpolated(_ output: FrameInterpolator.Output) {
        let receivedAt = output.realReceivedAt
        let interpolatedTrace = FrameTrace(receivedAt: receivedAt,
                                           decodedAt: output.interpolatedPTS.seconds)
        enqueue(output.interpolated, decodeAt: output.interpolatedPTS.seconds,
                trace: interpolatedTrace)
        let realTrace = FrameTrace(receivedAt: receivedAt, decodedAt: output.realPTS.seconds)
        enqueue(output.real, decodeAt: output.realPTS.seconds, trace: realTrace)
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
        while pending.count + ready.count >= queueLimit {
            if !pending.isEmpty {
                pending.removeFirst()
                dropped += 1
            } else {
                // Every pool slot is already generated; drop this new source frame rather than
                // deleting work that is ready to present.
                dropped += 1
                break
            }
        }
        if pending.count + ready.count < queueLimit {
            pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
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
        var clearUniforms: ClearUniforms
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
        let siting = attachment(kCVImageBufferChromaLocationTopFieldKey)
        // H.264/HEVC 4:2:0 is left-sited by default. The shader assumes centred siting, so a
        // Left-sited chroma places the 960-wide sample at the left luma column, so its
        // centre is a quarter chroma texel to the right of the luma sample.
        let chromaShift: Float = siting == (kCVImageBufferChromaLocation_Left as String) ? 0.25 : 0
        var is2020 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        if tenBit && isPQ && matrix == nil {
            Self.hdrWarningLock.lock()
            if !Self.warnedHDRMatrix {
                Self.warnedHDRMatrix = true
                print("render: warning: HDR frame has no YCbCrMatrix; assuming ITU_R_2020")
            }
            Self.hdrWarningLock.unlock()
            is2020 = true
        }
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
            clearUniforms: ClearUniforms(m: m, offset: simd_float3(yOff, cOff, cOff),
                                         chroma: simd_float4(chromaShift, 0, 0, 0),
                                         scale: sampleScale, hdr: isPQ ? 1 : 0, cleanup: 0),
            isTenBit: tenBit, isHDR: isPQ)
    }

    // MARK: - Drawing

    private func spatialTarget(inputWidth: Int, inputHeight: Int,
                               outputWidth: Int, outputHeight: Int,
                               hdr: Bool) -> MTLFXSpatialScaler? {
        guard clearSpatialEnabled else { return nil }
        let key = "\(inputWidth)x\(inputHeight):\(outputWidth)x\(outputHeight):\(hdr ? "hdr" : "sdr")"
        if key == spatialKey { return spatialScaler }
        spatialKey = key
        spatialScaler = nil

        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.inputWidth = inputWidth
        descriptor.inputHeight = inputHeight
        descriptor.outputWidth = outputWidth
        descriptor.outputHeight = outputHeight
        descriptor.colorTextureFormat = .rgba16Float
        descriptor.outputTextureFormat = .rgba16Float
        descriptor.colorProcessingMode = hdr ? .hdr : .perceptual
        guard let scaler = descriptor.makeSpatialScaler(device: device) else {
            print("render: MTLFXSpatialScaler unavailable for \(key); Clear falls back to EWA")
            return nil
        }
        spatialScaler = scaler
        return scaler
    }

    private func easuTargetTexture(width: Int, height: Int) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        if let easuTexture, easuTexture.width == width, easuTexture.height == height {
            return easuTexture
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
        desc.storageMode = .private
        easuTexture = device.makeTexture(descriptor: desc)
        return easuTexture
    }

    private func lanczosTargetTexture(width: Int, height: Int) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        if let lanczosTexture, lanczosTexture.width == width, lanczosTexture.height == height {
            return lanczosTexture
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        lanczosTexture = device.makeTexture(descriptor: desc)
        return lanczosTexture
    }

    private func horizontalTargetTexture(width: Int, height: Int) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        if let horizontalTexture, horizontalTexture.width == width,
           horizontalTexture.height == height {
            return horizontalTexture
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        horizontalTexture = device.makeTexture(descriptor: desc)
        return horizontalTexture
    }

    /// Pre-render: decoded planes -> artifact clean-up -> one output-sized scale. Catmull-Rom
    /// reads a 1080p RGB intermediate; EASU reads the decoded planes directly and RCAS sharpens
    /// the target-size result. The display link only blits the finished texture.
    private func preRender(frame: QueuedFrame, slot: ReadyTexturePool.Slot,
                           out: (width: Int, height: Int), mode: UpscalingMode) -> ReadyFrame? {
        let crisp = mode == .crisp
        let clear = mode == .clear
        let pb = frame.buffer
        let submittedAt = frame.submittedAt
        frame.trace.markRenderStarted(CACurrentMediaTime())
        lock.lock()
        taken += 1
        let cleaning = cleanup
        let rcasSharpness = Float(sharpness)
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
        let spatial = clear ? spatialTarget(inputWidth: srcW, inputHeight: srcH,
                                            outputWidth: out.width, outputHeight: out.height,
                                            hdr: info.isHDR) : nil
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

        // Clean-up runs first on the decoded planes. Crisp skips it: the probe's EASU+RCAS
        // numbers and 400% crops were measured on raw planes, and the deband pass visibly softens
        // 1080p text before upscaling.
        var cleaned = false
        let useCleaner = cleaning && !info.isTenBit && mode != .clear
        if useCleaner {
            if let (l, c) = cleaner?.encode(cb, luma: luma, chroma: chroma, bits: 8) {
                (luma, chroma) = (l, c)
                cleaned = true
            } else if cleaner == nil, !warnedCleaner {
                warnedCleaner = true
                print("render: artifact clean-up unavailable; presenting the decoded planes")
            }
        }

        if !crisp {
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
            decodePass.colorAttachments[0].loadAction = .dontCare
            decodePass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            decodePass.colorAttachments[0].storeAction = .store
            guard let decodeEncoder = cb.makeRenderCommandEncoder(descriptor: decodePass) else {
                lock.lock()
                failEncoder += 1
                lock.unlock()
                return nil
            }
            var uniforms = info.uniforms
            var clearUniforms = info.clearUniforms
            clearUniforms.cleanup = cleaning && !info.isTenBit ? 1 : 0
            let encodedClear = clear && spatial != nil
            decodeEncoder.setRenderPipelineState(clear ? (encodedClear ? clearPipelineEncoded : clearPipeline) : pipeline)
            decodeEncoder.setFragmentTexture(luma, index: 0)
            decodeEncoder.setFragmentTexture(chroma, index: 1)
            if clear && encodedClear {
                decodeEncoder.setFragmentBuffer(sdrTransferLut, offset: 0, index: 2)

            }
            decodeEncoder.setFragmentBuffer(sdrForwardLut, offset: 0, index: 1)
            if clear {
                decodeEncoder.setFragmentBytes(&clearUniforms,
                                               length: MemoryLayout<ClearUniforms>.stride,
                                               index: 0)
            } else {
                decodeEncoder.setFragmentBytes(&uniforms,
                                               length: MemoryLayout<Uniforms>.stride,
                                               index: 0)
            }
            decodeEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            decodeEncoder.endEncoding()
        }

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
        if crisp {
            guard let easu = easuTargetTexture(width: outW, height: outH) else {
                lock.lock()
                failTexture += 1
                lock.unlock()
                return nil
            }
            let easuPass = MTLRenderPassDescriptor()
            easuPass.colorAttachments[0].texture = easu
            easuPass.colorAttachments[0].loadAction = .dontCare
            easuPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            easuPass.colorAttachments[0].storeAction = .store
            guard let easuEncoder = cb.makeRenderCommandEncoder(descriptor: easuPass) else {
                lock.lock()
                failEncoder += 1
                lock.unlock()
                return nil
            }
            var uniforms = info.uniforms
            easuEncoder.setViewport(MTLViewport(
                originX: Double(originX), originY: Double(originY),
                width: Double(viewW), height: Double(viewH), znear: 0, zfar: 1))
            easuEncoder.setRenderPipelineState(easuPipeline)
            easuEncoder.setFragmentTexture(luma, index: 0)
            easuEncoder.setFragmentTexture(chroma, index: 1)
            easuEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            easuEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            easuEncoder.endEncoding()

            let rcasPass = MTLRenderPassDescriptor()
            rcasPass.colorAttachments[0].texture = slot.texture
            rcasPass.colorAttachments[0].loadAction = .dontCare
            rcasPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            rcasPass.colorAttachments[0].storeAction = .store
            guard let rcasEncoder = cb.makeRenderCommandEncoder(descriptor: rcasPass) else {
                lock.lock()
                failEncoder += 1
                lock.unlock()
                return nil
            }
            rcasEncoder.setViewport(MTLViewport(
                originX: 0, originY: 0, width: Double(outW), height: Double(outH),
                znear: 0, zfar: 1))
            rcasEncoder.setRenderPipelineState(rcasPipeline)
            rcasEncoder.setFragmentTexture(easu, index: 0)
            // Clear uses 0.25; Crisp's stored value defaults to the same light pass.
            // HDR-peak numbers were measured at 0.2, so run the probe again when changing this.
            var rcas = RcasUniforms(sharpness: rcasSharpness, hdr: info.isHDR ? 1 : 0)
            rcasEncoder.setFragmentBytes(&rcas, length: MemoryLayout<RcasUniforms>.stride, index: 0)
            rcasEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            rcasEncoder.endEncoding()
        } else if clear {
            if let scaler = spatial {
                scaler.colorTexture = presentTexture
                scaler.outputTexture = slot.texture
                scaler.encode(commandBuffer: cb)
            } else {
                let ewaPass = MTLRenderPassDescriptor()
                ewaPass.colorAttachments[0].texture = slot.texture
                ewaPass.colorAttachments[0].loadAction = .dontCare
                ewaPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
                ewaPass.colorAttachments[0].storeAction = .store
                guard let ewa = cb.makeRenderCommandEncoder(descriptor: ewaPass) else {
                    lock.lock(); failEncoder += 1; lock.unlock(); return nil
                }
                ewa.setViewport(MTLViewport(
                    originX: Double(originX), originY: Double(originY),
                    width: Double(viewW), height: Double(viewH), znear: 0, zfar: 1))
                ewa.setRenderPipelineState(info.isHDR ? ewaPipeline : ewaSDRPipeline)
                ewa.setFragmentTexture(presentTexture!, index: 0)
                ewa.setFragmentBuffer(jincLut, offset: 0, index: 1)
                ewa.setFragmentBuffer(sdrTransferLut, offset: 0, index: 2)
                var scale = ClearScaleUniforms(hdr: info.isHDR ? 1 : 0)
                ewa.setFragmentBytes(&scale, length: MemoryLayout<ClearScaleUniforms>.stride, index: 0)
                ewa.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                ewa.endEncoding()
            }
        } else {
            let presentPass = MTLRenderPassDescriptor()
            presentPass.colorAttachments[0].texture = slot.texture
            presentPass.colorAttachments[0].loadAction = .dontCare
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
        }
        let outSize = (outW, outH)

        let scaleLabel = outH >= 2000 ? "4K" : "1440p"
        let pipelineName: String
        switch mode {
        case .crisp: pipelineName = "EASU+RCAS \(scaleLabel)"
        case .clear: pipelineName = spatial != nil ? "Clear + MetalFX \(scaleLabel)" : "Clear \(scaleLabel)"
        case .off: pipelineName = "Catmull-Rom"
        }
        let modeLine = "native \(srcH)p60 \(info.isHDR ? "HDR10" : "SDR")" + (cleaned ? " clean" : "") + " · " + pipelineName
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
                self?.record(gpuMs: ms, latencyMs: latency, mode: modeLine,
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
                          view: (x: originX, y: originY, width: viewW, height: viewH), mode: mode)
    }

    private func presentReady(_ ready: ReadyFrame, drawable: CAMetalDrawable) -> Bool {
        // An Off frame is already letterboxed into the drawable size captured at encode time.
        // If geometry changed while it waited, drop it rather than fitting the old bars into the
        // new drawable (which would show a shrunken, double-letterboxed picture).
        if ready.mode == .off,
           drawable.texture.width != ready.out.width || drawable.texture.height != ready.out.height {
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
        let dstW = drawable.texture.width, dstH = drawable.texture.height
        let aspect = Double(ready.out.width) / Double(max(1, ready.out.height))
        var viewW = dstW
        var viewH = Int((Double(dstW) / max(aspect, 0.001)).rounded())
        if viewH > dstH {
            viewH = dstH
            viewW = Int((Double(dstH) * aspect).rounded())
        }
        encoder.setViewport(MTLViewport(
            originX: Double((dstW - viewW) / 2), originY: Double((dstH - viewH) / 2),
            width: Double(viewW), height: Double(viewH),
            znear: 0, zfar: 1))
        let exactCopy = viewW == ready.out.width && viewH == ready.out.height
        let hdrDrawable = drawable.texture.pixelFormat == .rgba16Float
        encoder.setRenderPipelineState(exactCopy
            ? (hdrDrawable ? copyPipelineHDR : copyPipeline)
            : (hdrDrawable ? fitPipelineHDR : fitPipeline))
        var fitSharpness: Float = 0
        if !exactCopy || hdrDrawable {
            lock.lock()
            let headroom = cachedEDRHeadroom
            fitSharpness = !exactCopy && ready.mode == .clear ? Float(sharpness) : 0
            lock.unlock()
            var fitUniforms = FitUniforms(
                sharpness: fitSharpness,
                hdr: hdrDrawable ? 1 : 0,
                headroom: hdrDrawable ? headroom : 1)
            encoder.setFragmentBytes(&fitUniforms, length: MemoryLayout<FitUniforms>.stride, index: 0)
        }
        if !loggedFitParams {
            loggedFitParams = true
            lock.lock()
            let cb = cachedBounds
            let backing = cachedBackingScale
            let contents = cachedLayerContentsScale
            let layerDrawable = cachedLayerDrawableSize
            lock.unlock()
            print(String(format: "render: fit hdr=%d exactCopy=%d sharpness=%.2f in=%dx%d drawable=%dx%d mode=%@ format=%d bounds=%.0fx%.0f backing=%.2f contents=%.1f layerDrawable=%dx%d",
                         hdrDrawable ? 1 : 0, exactCopy ? 1 : 0, fitSharpness,
                         ready.out.width, ready.out.height, dstW, dstH,
                         ready.mode.rawValue, drawable.texture.pixelFormat.rawValue,
                         cb.width, cb.height, backing, contents,
                         layerDrawable.width, layerDrawable.height))
        }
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
        lock.lock()
        let hdrActiveNow = hdrActive
        lock.unlock()
        if hdrActiveNow { refreshEDRHeadroom() }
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
        let upscaleName: String
        let tier = targetResolution == .p2160 ? "4K" : "1440p"
        switch upscalingMode {
        case .crisp:
            upscaleName = String(format: "Crisp %@ %d×%d S%.2f", tier, out.0, out.1, sharpness)
        case .clear:
            upscaleName = "Clear \(tier) \(out.0)×\(out.1)"
        case .off:
            upscaleName = "Off · Catmull \(out.0)×\(out.1)"
        }
        let hdr = hdrActive
        let frameGenActive = isFrameGenerationActive && !hdrActive
        let fiMs = frameGenActive ? frameInterpolator.currentLatencyMs() : 0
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
            hdr: hdr,
            upscale: upscaleName,
            frameGeneration: frameGenActive,
            sourceFPS: frameGenActive ? 60 : shownFPS,
            fiMs: fiMs)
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

    private static func makeJincLut(_ device: MTLDevice) -> MTLBuffer {
        let count = 128
        let radius = 2.1912
        let blur = 0.92
        var values = [Float16](repeating: 0, count: count)
        for i in 0..<count {
            let u = Double(i) / Double(count - 1)
            let r = sqrt(u) * radius
            func jinc(_ v: Double) -> Double {
                if abs(v) < 1e-9 { return 1.0 }
                return 2.0 * Darwin.j1(v) / v
            }
            values[i] = Float16(jinc(Double.pi * r / blur) * jinc(Double.pi * r / (blur * radius)))
        }
        return device.makeBuffer(bytes: values, length: count * MemoryLayout<Float16>.stride,
                                 options: .storageModeShared)!
    }
    private static func makeTransferLut(_ device: MTLDevice, hdr: Bool) -> MTLBuffer {
        let count = 4096
        let center = 0.75, slope = 6.5
        let offset = 1.0 / (1.0 + exp(slope * center))
        let scale = 1.0 / (1.0 + exp(slope * (center - 1.0))) - offset
        var values = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let x = Double(i) / Double(count - 1)
            let encoded: Double
            if hdr {
                let p = pow(max(x, 0), 0.1593017578125)
                encoded = pow((0.8359375 + 18.8515625 * p) / (1.0 + 18.6875 * p), 78.84375)
            } else {
                let v = min(max(x, 0), 1)
                let bias = log(offset / (1.0 - offset))
                let raw = 1.0 / (1.0 + exp(-(v * slope + bias)))
                let linear = min(max((raw - offset) / scale, 0), 1)
                encoded = pow(linear, 1.0 / 2.4)
            }
            values[i] = Float(min(max(encoded, 0), 1))
        }
        return device.makeBuffer(bytes: values, length: count * MemoryLayout<Float>.stride,
                                 options: .storageModeShared)!
    }
    private static func makeSDRForwardLut(_ device: MTLDevice) -> MTLBuffer {
        let count = 4096
        let center = 0.75, slope = 6.5
        let offset = 1.0 / (1.0 + exp(slope * center))
        let scale = 1.0 / (1.0 + exp(slope * (center - 1.0))) - offset
        let bias = log(offset / (1.0 - offset))
        var values = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let encoded = Double(i) / Double(count - 1)
            let linear = pow(encoded, 2.4)
            let sig = min(max(linear * scale + offset, 0.000001), 0.999999)
            let value = (log(sig / (1.0 - sig)) - bias) / slope
            values[i] = Float(min(max(value, 0), 1))
        }
        return device.makeBuffer(bytes: values, length: count * MemoryLayout<Float>.stride,
                                 options: .storageModeShared)!
    }
}

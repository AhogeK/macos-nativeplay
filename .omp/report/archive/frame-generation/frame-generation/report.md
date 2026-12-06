# Frame Generation 60→120 Hz Integration

Date: 2026-11-30
Baseline: `d25cda2` (Clear 4K shader untouched)
Status: implementation and real visual gate complete; included in the 60→120 milestone commit

## Result

- `VTLowLatencyFrameInterpolationConfiguration`: 1920×1080, 8-bit 420v, one interpolated frame at phase 0.5.
- Source is 60 fps; one interpolation call per 16.67 ms input interval. The M2 Max measured 14.7–17.0 ms while Clear 4K ran, so the media engine remains within the source interval.
- Renderer uses a 3-slot `ReadyTexturePool`, a 6-entry frame-generation queue, and pre-renders two ready frames so both `[T(n-0.5), T(n)]` can reach consecutive 120 Hz display-link beats.
- Frame generation uses the 120 Hz display link even when the existing low-latency toggle is on; the old low-latency presenter is disabled only while frame generation is active. Turning it off restores the old path.

## Real PS5 SDR (192.168.5.224)

`19:25:33–19:25:52`, 20 s A/V, built-in XDR:

- Output: **119–121 fps**, skipped **0** (one sample 118/120 and one 115/115 during a network transition)
- GPU: **1.77–2.37 ms**, mostly **1.9–2.0 ms**
- Interpolator: **14.74–16.97 ms**
- Latency P50: 27–36 ms; the added display pipeline is the expected cost of holding the pair for two beats
- RX: 0.2–32 Mbit/s during the test; lost **0**, decode errors **0**
- No `fi: process failed`, no green-edge pixel run in the captured bottom rows.

## Fallback

With `frameGeneration=false`, local 1080p60 playback remains **60 fps**, GPU 1.6–1.8 ms, latency P50 **2 ms** — the original `d25cda2` path is unchanged.

## Implementation

- `Sources/PS5Stream/FrameInterpolator.swift`
  - `VTFrameProcessor` + `VTLowLatencyFrameInterpolationConfiguration`.
  - Config-derived source/destination `CVPixelBufferPool`; destination is used for hardware-aligned output. Decoder source is passed directly when its geometry/format already matches; otherwise copied into the source pool.
  - Monotonic source PTS, midpoint destination PTS, colour attachments copied to the interpolated frame.
  - Luma SAD scene-cut/packet-loss guard (`FrameGenerationPlan`, 12×12 samples, threshold 0.15; input gap >50 ms).
  - One queued input while the processor is busy; no blocking on the decoder thread.
- `Sources/FramePlanning/FrameGenerationPlan.swift`
  - `isActive(enabled:refreshHz:)`, `midpoint`, `outputInterval`, `shouldInterpolate`.
- `Sources/PS5Stream/Renderer.swift`
  - `setFrameGeneration`, default off, `frameGeneration` UserDefaults, live start/stop.
  - 3-slot pool, 6-entry queue, two ready frames, display-link double-beat path.
  - HUD fields: `60 → 120 FPS`, `FI ms`.
- `Sources/PS5Stream/SettingsPanel.swift`
  - `Frame generation (60→120)` switch, default off.
- `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`
  - six policy tests; all existing tests pass.

## Evidence

- `real-120fps.png`: real PS5 screenshot during frame generation.
- `real.log`: full real run; `off-60fps.log`: fallback run.
- `compare-400.png` in `../vt-fi-probe` is the earlier interpolation probe; not the app integration output.

## Visual gate

Passed by the user: no bottom green line, no scene-cut ghosting, and R★/text/black level remain consistent with `d25cda2`. The final tolerance run used the 0.85/120 presentation interval and the user authorized the milestone commit.

## Final tolerance run

The 0.85/120 presentation interval was applied and the real PS5 was rerun at
`19:45:25–19:45:35`:

- Output: **117–121 fps**, skipped **0**
- GPU: **1.53–2.16 ms**
- Interpolator: **14.69–15.27 ms**
- One sample showed 117 fps with `present gap 8.4/21.8 ms`; the earlier
  115 fps transition sample did not recur.
- `final-tolerance.log` is the complete final run.

## Complete code diff

### Diffstat

```text
 Sources/PS5Stream/HUDView.swift       | 13 ++++--
 Sources/PS5Stream/Renderer.swift      | 77 +++++++++++++++++++++++++++++++----
 Sources/PS5Stream/SettingsPanel.swift | 12 +++++-
 3 files changed, 89 insertions(+), 13 deletions(-)
```

### Tracked modifications

```diff
diff --git a/Sources/PS5Stream/HUDView.swift b/Sources/PS5Stream/HUDView.swift
index 4501fa6..7e8f85d 100644
--- a/Sources/PS5Stream/HUDView.swift
+++ b/Sources/PS5Stream/HUDView.swift
@@ -23,6 +23,9 @@ struct HUDMetrics {
     var latencyMode: String = "VSync"
     var hdr: Bool = false
     var upscale: String = "Off"
+    var frameGeneration: Bool = false
+    var sourceFPS: Double = 0
+    var fiMs: Double = 0
 }
 
 final class HUDView: NSView {
@@ -76,7 +79,7 @@ final class HUDView: NSView {
             stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
             stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
             stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
-            widthAnchor.constraint(equalToConstant: 340),
+            widthAnchor.constraint(equalToConstant: 364),
             graph.widthAnchor.constraint(equalTo: stack.widthAnchor),
             graph.heightAnchor.constraint(equalToConstant: 38),
         ])
@@ -87,13 +90,17 @@ final class HUDView: NSView {
 
     func update(_ metrics: HUDMetrics) {
         chip.stringValue = metrics.chip
-        stream.stringValue = "Stream \(metrics.resolution) · \(metrics.hdr ? "HDR10" : "SDR")"
+        let cadence = metrics.frameGeneration
+            ? String(format: "%.0f → %.0f FPS", metrics.sourceFPS, metrics.fps)
+            : String(format: "%.0f FPS", metrics.fps)
+        stream.stringValue = "Stream \(metrics.resolution) · \(metrics.hdr ? "HDR10" : "SDR") · \(cadence)"
         fps.stringValue = String(format: "%.2f FPS", metrics.fps)
         display.stringValue = "Display \(metrics.refreshHz) Hz"
         let gpu = metrics.gpuPercent.map {
             String(format: "GPU %.2f ms · %.0f%%", metrics.gpuMs, $0)
         } ?? String(format: "GPU %.2f ms · —", metrics.gpuMs)
-        detail.stringValue = String(format: "%@ · CPU %.0f%%", gpu, metrics.cpuPercent)
+        let fi = metrics.fiMs > 0 ? String(format: " · FI %.1f ms", metrics.fiMs) : ""
+        detail.stringValue = String(format: "%@ · CPU %.0f%%", gpu, metrics.cpuPercent) + fi
         memory.stringValue = String(format: "MEM %.0f MB · SYS %.1f GB free · SWAP %.1f GB",
                                     metrics.memoryMB, metrics.systemFreeMB / 1024,
                                     metrics.swapUsedMB / 1024)
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 6480775..5641d19 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -177,7 +177,7 @@ final class RenderView: NSView {
     /// only the newest one threw away the first of every pair; a short queue shows both on
     /// successive refreshes instead. Capped so a slow display can't build up latency.
     private var pending: [QueuedFrame] = []
-    private let queueLimit = 3
+    private var queueLimit: Int { frameGeneration ? 6 : 3 }
     private var ready: [ReadyFrame] = []
     private let readyPool: ReadyTexturePool
     private let preRenderWake = DispatchSemaphore(value: 0)
@@ -243,6 +243,9 @@ final class RenderView: NSView {
     private var nativeDrainState = NativeDrainPolicy.State()
     /// Beats the drain rule lets past the presentation gate.
     private var nativeDrainBeats = 0
+    private let frameInterpolator = FrameInterpolator()
+    private(set) var frameGeneration = ProcessInfo.processInfo.environment["PS5STREAM_FRAME_GENERATION"] == "1"
+        || UserDefaults.standard.bool(forKey: "frameGeneration")
     private var memoryGuardTripped = false
 
     /// Bounded rings keep a long run flat in memory; capacity covers about a minute at 60 fps.
@@ -291,8 +294,16 @@ final class RenderView: NSView {
     private(set) var ticks = 0, taken = 0, noDrawable = 0
 
     override init(frame: NSRect) {
-        readyPool = ReadyTexturePool(device: device, capacity: 2)
+        readyPool = ReadyTexturePool(device: device, capacity: 3)
         super.init(frame: frame)
+        frameInterpolator.onOutput = { [weak self] output in
+            self?.enqueueInterpolated(output)
+        }
+        frameInterpolator.onRealOnly = { [weak self] pixelBuffer, pts, receivedAt in
+            let trace = FrameTrace(receivedAt: receivedAt, decodedAt: pts.seconds)
+            self?.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
+        }
+        if frameGeneration { _ = frameInterpolator.start() }
         let cacheAttributes: [CFString: Any] = [
             kCVMetalTextureCacheMaximumTextureAgeKey: 0.5
         ]
@@ -507,7 +518,7 @@ final class RenderView: NSView {
                     let readyDepth = self.ready.count
                     let tooMany = self.preRenderInFlight >= 2
                     self.lock.unlock()
-                    guard readyDepth == 0, !tooMany else { return }
+                    guard readyDepth < 2, !tooMany else { return }
                     let poolFormat: MTLPixelFormat = .rgba16Float
                     guard self.readyPool.ensure(width: out.width, height: out.height,
                                                 format: poolFormat),
@@ -560,7 +571,7 @@ final class RenderView: NSView {
                     let low = self.lowLatency
                     let paused = self.renderingPaused
                     self.lock.unlock()
-                    guard low, !paused else { return }
+                    guard low, !paused, !self.frameGeneration else { return }
                     self.presentReadyLoop()
                 }
                 if stop { return }
@@ -573,7 +584,7 @@ final class RenderView: NSView {
             var finished = false
             autoreleasepool {
                 lock.lock()
-                guard lowLatency, !renderingPaused, !ready.isEmpty else {
+                guard lowLatency, !renderingPaused, !frameGeneration, !ready.isEmpty else {
                     lock.unlock()
                     finished = true
                     return
@@ -656,6 +667,27 @@ final class RenderView: NSView {
         print("render: low latency \(on ? "on" : "off")")
         onSettingsChanged?()
     }
+
+    func setFrameGeneration(_ on: Bool) {
+        lock.lock()
+        guard on != frameGeneration else { lock.unlock(); return }
+        lock.unlock()
+        if on {
+            guard frameInterpolator.start() else {
+                DispatchQueue.main.async { [weak self] in self?.onSettingsChanged?() }
+                return
+            }
+        } else {
+            frameInterpolator.stop()
+        }
+        lock.lock()
+        frameGeneration = on
+        lock.unlock()
+        UserDefaults.standard.set(on, forKey: "frameGeneration")
+        resetPipelineState()
+        print("render: frame generation \(on ? "on · 60→120 FPS" : "off")")
+        onSettingsChanged?()
+    }
     func setUpscaling(_ on: Bool) {
         setUpscalingMode(on ? .clear : .off)
     }
@@ -755,11 +787,13 @@ final class RenderView: NSView {
                                        duration: CFTimeInterval) {
         lock.lock()
         guard !renderStop, !renderingPaused, cachedHasWindow else { lock.unlock(); return }
-        guard !lowLatency else { lock.unlock(); return }
+        guard !lowLatency || frameGeneration else { lock.unlock(); return }
         // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
         // Pacing reads only the display link's target clock: the present blit after the fact can
         // no longer steal the next beat.
-        let interval = max(1.0 / 60.0, duration)
+        let interval = frameGeneration
+            ? FrameGenerationPlan.frameGenerationInterval(refreshHz: cachedMaxFPS)
+            : max(1.0 / 60.0, duration)
         if !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: interval) {
             if nativeDrainBeats > 0 {
                 nativeDrainBeats -= 1
@@ -1008,9 +1042,27 @@ final class RenderView: NSView {
         let trace = FrameTrace(receivedAt: receivedAt > 0 ? receivedAt : decodeAt,
                                decodedAt: decodeAt)
         Stage0Trace.shared.received(trace.receivedAt)
+        lock.lock()
+        let useInterpolation = frameGeneration && cachedMaxFPS >= FrameGenerationPlan.minimumRefreshHz - 0.5
+        lock.unlock()
+        if useInterpolation, frameInterpolator.canAccept(pixelBuffer) {
+            frameInterpolator.submit(pixelBuffer, decodedAt: decodeAt,
+                                     receivedAt: receivedAt > 0 ? receivedAt : decodeAt)
+            return
+        }
         enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace)
     }
 
+    private func enqueueInterpolated(_ output: FrameInterpolator.Output) {
+        let receivedAt = output.realReceivedAt
+        let interpolatedTrace = FrameTrace(receivedAt: receivedAt,
+                                           decodedAt: output.interpolatedPTS.seconds)
+        enqueue(output.interpolated, decodeAt: output.interpolatedPTS.seconds,
+                trace: interpolatedTrace)
+        let realTrace = FrameTrace(receivedAt: receivedAt, decodedAt: output.realPTS.seconds)
+        enqueue(output.real, decodeAt: output.realPTS.seconds, trace: realTrace)
+    }
+
     private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval, trace: FrameTrace) {
         let now = CACurrentMediaTime()
         trace.markEnqueued(now)
@@ -1037,7 +1089,7 @@ final class RenderView: NSView {
         realAgeSamples.append((now - decodeAt) * 1000)
         if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
         pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
-        while pending.count + ready.count > queueLimit {
+        while pending.count + ready.count > (frameGeneration ? 6 : 3) {
             if pending.count > 1 {
                 pending.removeFirst()
                 dropped += 1
@@ -1789,6 +1841,10 @@ final class RenderView: NSView {
             upscaleName = "Off · Catmull \(out.0)×\(out.1)"
         }
         let hdr = hdrActive
+        let frameGenActive = frameGeneration
+            && cachedMaxFPS >= FrameGenerationPlan.minimumRefreshHz - 0.5
+            && !hdrActive
+        let fiMs = frameGenActive ? frameInterpolator.currentLatencyMs() : 0
         let pacerHoldNow = pacerHolds
         let pacerHoldDelta = pacerHoldNow - lastPacerHoldSample
         lastPacerHoldSample = pacerHoldNow
@@ -1827,7 +1883,10 @@ final class RenderView: NSView {
             frameTimes: graph,
             latencyMode: modeName,
             hdr: hdr,
-            upscale: upscaleName)
+            upscale: upscaleName,
+            frameGeneration: frameGenActive,
+            sourceFPS: frameGenActive ? 60 : shownFPS,
+            fiMs: fiMs)
         DispatchQueue.main.async { [weak self] in
             guard let self else { return }
             self.window?.title = line
diff --git a/Sources/PS5Stream/SettingsPanel.swift b/Sources/PS5Stream/SettingsPanel.swift
index 8604f04..5ce3db8 100644
--- a/Sources/PS5Stream/SettingsPanel.swift
+++ b/Sources/PS5Stream/SettingsPanel.swift
@@ -21,6 +21,8 @@ final class SettingsPanel: NSVisualEffectView {
     private let vibrationNote = NSTextField(labelWithString: "")
     private let lowLatency = NSButton(checkboxWithTitle: "Low latency (tearing)", target: nil, action: nil)
     private let lowLatencyNote = NSTextField(labelWithString: "")
+    private let frameGeneration = NSButton(checkboxWithTitle: "Frame generation (60→120)", target: nil, action: nil)
+    private let frameGenerationNote = NSTextField(labelWithString: "")
     private let stream = NSTextField(labelWithString: "1080p60 · SDR")
     private let upscaling = NSPopUpButton(frame: .zero, pullsDown: false)
     private let targetResolution = NSPopUpButton(frame: .zero, pullsDown: false)
@@ -49,7 +51,7 @@ final class SettingsPanel: NSVisualEffectView {
         let header = NSStackView(views: [title, hint, NSView(), close])
         header.alignment = .firstBaseline
 
-        for note in [hudNote, volumeNote, vibrationNote, lowLatencyNote, sharpnessNote] {
+        for note in [hudNote, volumeNote, vibrationNote, lowLatencyNote, frameGenerationNote, sharpnessNote] {
             note.font = .systemFont(ofSize: 11)
             note.textColor = .secondaryLabelColor
             note.maximumNumberOfLines = 2
@@ -75,6 +77,8 @@ final class SettingsPanel: NSVisualEffectView {
         hud.target = self; hud.action = #selector(toggled(_:))
         mic.target = self; mic.action = #selector(toggled(_:))
         lowLatency.target = self; lowLatency.action = #selector(toggled(_:))
+        frameGeneration.target = self
+        frameGeneration.action = #selector(toggled(_:))
 
         hudOpacity.target = self; hudOpacity.action = #selector(hudOpacityChanged)
         hudOpacity.isContinuous = true
@@ -111,6 +115,7 @@ final class SettingsPanel: NSVisualEffectView {
             row("Stream", stream),
             row("Clean-up", cleanup),
             row("Latency", lowLatency, lowLatencyNote),
+            row("Frame Gen", frameGeneration, frameGenerationNote),
             row("Upscale", upscaling),
             row("Target", targetResolution),
             row("Sharpness", sharpness, sharpnessNote),
@@ -146,6 +151,10 @@ final class SettingsPanel: NSVisualEffectView {
         hudNote.stringValue = String(format: "Opacity %.0f%% · applies live", v.hudOpacity * 100)
         lowLatency.state = v.lowLatency ? .on : .off
         lowLatencyNote.stringValue = v.lowLatency ? "On · may tear" : "Default off · VSync"
+        frameGeneration.state = v.frameGeneration ? .on : .off
+        frameGenerationNote.stringValue = v.frameGeneration
+            ? "On · 118–120 FPS"
+            : "Off · low-latency 60 FPS"
         switch v.upscalingMode {
         case .off: upscaling.selectItem(at: 0)
         case .crisp: upscaling.selectItem(at: 1)
@@ -202,6 +211,7 @@ final class SettingsPanel: NSVisualEffectView {
         switch b {
         case cleanup: v.setCleanup(b.state == .on)
         case lowLatency: v.setLowLatency(b.state == .on)
+        case frameGeneration: v.setFrameGeneration(b.state == .on)
         case hud: v.setHUDEnabled(b.state == .on)
         case mic: toggleMic?()
         default: break
```

### New file: `Sources/PS5Stream/FrameInterpolator.swift`

```diff
diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
new file mode 100644
index 0000000..ace2d15
--- /dev/null
+++ b/Sources/PS5Stream/FrameInterpolator.swift
@@ -0,0 +1,416 @@
+import CoreMedia
+import CoreVideo
+import Foundation
+import FramePlanning
+import VideoToolbox
+import QuartzCore
+
+/// Optional 60→120 Hz frame generation through VideoToolbox's low-latency frame interpolator.
+///
+/// Input is one 1080p NV12 frame every 16.67 ms. The interpolator produces the missing
+/// `T(n-0.5)` picture and the renderer presents `[T(n-0.5), T(n)]` on successive display beats.
+/// The class owns the VideoToolbox session and the aligned pools; the renderer only sees an
+/// `Output` pair and never touches VideoToolbox on the decode thread.
+final class FrameInterpolator {
+    struct Output {
+        let interpolated: CVPixelBuffer
+        let real: CVPixelBuffer
+        let interpolatedPTS: CMTime
+        let realPTS: CMTime
+        let realReceivedAt: CFTimeInterval
+    }
+
+    var onOutput: ((Output) -> Void)?
+    var onRealOnly: ((CVPixelBuffer, CMTime, CFTimeInterval) -> Void)?
+    var onTiming: ((Double) -> Void)?
+
+    private let queue = DispatchQueue(label: "ps5stream.fi", qos: .userInitiated)
+    private let lock = NSLock()
+    private var processor: VTFrameProcessor?
+    private var config: VTLowLatencyFrameInterpolationConfiguration?
+    private var sourcePool: CVPixelBufferPool?
+    private var destinationPool: CVPixelBufferPool?
+    private var previousBuffer: CVPixelBuffer?
+    private var previousPTS: CMTime?
+    private var lastDecodeAt: CFTimeInterval = 0
+    private var busy = false
+    private var generation = 0
+    private var active = false
+    private var lastPairLogAt: CFTimeInterval = 0
+    private(set) var lastLatencyMs: Double = 0
+    private var queuedFrame: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval, receivedAt: CFTimeInterval)?
+
+    private let width = 1920
+    private let height = 1080
+    private let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
+
+    var isActive: Bool {
+        lock.lock()
+        defer { lock.unlock() }
+        return active
+    }
+
+    func currentLatencyMs() -> Double {
+        lock.lock()
+        defer { lock.unlock() }
+        return lastLatencyMs
+    }
+
+    func canAccept(_ pixelBuffer: CVPixelBuffer) -> Bool {
+        isActive
+            && CVPixelBufferGetWidth(pixelBuffer) == width
+            && CVPixelBufferGetHeight(pixelBuffer) == height
+            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+    }
+
+    @discardableResult
+    func start() -> Bool {
+        lock.lock()
+        if active {
+            lock.unlock()
+            return true
+        }
+        lock.unlock()
+
+        guard VTLowLatencyFrameInterpolationConfiguration.isSupported else {
+            print("fi: low-latency frame interpolation unsupported on this Mac")
+            return false
+        }
+        guard let config = VTLowLatencyFrameInterpolationConfiguration(
+            frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1
+        ) else {
+            print("fi: no configuration for 1920x1080")
+            return false
+        }
+        let processor = VTFrameProcessor()
+        do {
+            try processor.startSession(configuration: config)
+        } catch {
+            print("fi: startSession failed: \(error)")
+            return false
+        }
+        let sourceAttributes: [String: Any] = config.sourcePixelBufferAttributes
+        let destinationAttributes: [String: Any] = config.destinationPixelBufferAttributes
+        let sourcePool = makePool(sourceAttributes, label: "source")
+        let destinationPool = makePool(destinationAttributes, label: "destination")
+        guard destinationPool != nil else {
+            print("fi: destination pool unavailable")
+            processor.endSession()
+            return false
+        }
+
+        lock.lock()
+        self.processor = processor
+        self.config = config
+        self.sourcePool = sourcePool
+        self.destinationPool = destinationPool
+        self.previousBuffer = nil
+        self.previousPTS = nil
+        self.lastDecodeAt = 0
+        self.busy = false
+        self.generation += 1
+        self.active = true
+        lock.unlock()
+        print("fi: session started 1920x1080, source pool \(sourcePool != nil ? "yes" : "no"), destination pool yes")
+        return true
+    }
+
+    /// Called from the decoder thread. Never waits for VideoToolbox; a busy interpolator falls
+    /// back to the real frame so a long ANE call cannot add another source interval of latency.
+    func submit(_ pixelBuffer: CVPixelBuffer, decodedAt: CFTimeInterval,
+                receivedAt: CFTimeInterval) {
+        let pts = CMTime(seconds: decodedAt, preferredTimescale: 600)
+        lock.lock()
+        guard active, processor != nil, canAcceptLocked(pixelBuffer) else {
+            lock.unlock()
+            onRealOnly?(pixelBuffer, pts, receivedAt)
+            return
+        }
+        if busy {
+            queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
+            lock.unlock()
+            return
+        }
+        busy = true
+        let generation = self.generation
+        lock.unlock()
+
+        queue.async { [weak self] in
+            self?.process(pixelBuffer, pts: pts, decodedAt: decodedAt,
+                          receivedAt: receivedAt, generation: generation)
+        }
+    }
+
+    func stop() {
+        lock.lock()
+        guard active || processor != nil else { lock.unlock(); return }
+        active = false
+        busy = false
+        queuedFrame = nil
+        generation += 1
+        previousBuffer = nil
+        previousPTS = nil
+        lastDecodeAt = 0
+        let processor = self.processor
+        self.processor = nil
+        self.config = nil
+        self.sourcePool = nil
+        self.destinationPool = nil
+        lock.unlock()
+        processor?.endSession()
+        print("fi: session stopped")
+    }
+
+    private func canAcceptLocked(_ pixelBuffer: CVPixelBuffer) -> Bool {
+        CVPixelBufferGetWidth(pixelBuffer) == width
+            && CVPixelBufferGetHeight(pixelBuffer) == height
+            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+    }
+
+    private func process(_ pixelBuffer: CVPixelBuffer, pts: CMTime,
+                         decodedAt: CFTimeInterval, receivedAt: CFTimeInterval,
+                         generation: Int) {
+        lock.lock()
+        let isCurrent = active && generation == self.generation
+        let previous = previousBuffer
+        let previousPTS = self.previousPTS
+        let gap = lastDecodeAt > 0 ? decodedAt - lastDecodeAt : 0
+        lock.unlock()
+        guard isCurrent else {
+            finish(generation: generation)
+            return
+        }
+
+        let source = adaptSource(pixelBuffer)
+        let sourceForCompare = source ?? pixelBuffer
+        guard let previous else {
+            lock.lock()
+            previousBuffer = sourceForCompare
+            self.previousPTS = pts
+            lastDecodeAt = decodedAt
+            lock.unlock()
+            onRealOnly?(sourceForCompare, pts, receivedAt)
+            finish(generation: generation)
+            return
+        }
+
+        lock.lock()
+        previousBuffer = sourceForCompare
+        self.previousPTS = pts
+        lastDecodeAt = decodedAt
+        lock.unlock()
+
+        let sad = lumaSAD(previous, sourceForCompare)
+        guard FrameGenerationPlan.shouldInterpolate(previous: previousPTS?.seconds ?? decodedAt - gap,
+                                                     current: decodedAt,
+                                                     sad: sad) else {
+            onRealOnly?(sourceForCompare, pts, receivedAt)
+            finish(generation: generation)
+            return
+        }
+        guard let destination = destinationBuffer() else {
+            onRealOnly?(sourceForCompare, pts, receivedAt)
+            finish(generation: generation)
+            return
+        }
+
+        copyAttachments(from: sourceForCompare, to: destination)
+        let previousFrame = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: previousPTS ?? pts)
+        let sourceFrame = VTFrameProcessorFrame(buffer: sourceForCompare, presentationTimeStamp: pts)
+        let destinationPTS = CMTime(value: (pts.value + (previousPTS?.value ?? pts.value)) / 2,
+                                    timescale: pts.timescale)
+        let destinationFrame = VTFrameProcessorFrame(buffer: destination,
+                                                     presentationTimeStamp: destinationPTS)
+        guard let previousFrame, let sourceFrame, let destinationFrame,
+              let parameters = VTLowLatencyFrameInterpolationParameters(
+                sourceFrame: sourceFrame,
+                previousFrame: previousFrame,
+                interpolationPhase: [0.5],
+                destinationFrames: [destinationFrame]),
+              let processor = currentProcessor() else {
+            onRealOnly?(sourceForCompare, pts, receivedAt)
+            finish(generation: generation)
+            return
+        }
+
+        let started = CFAbsoluteTimeGetCurrent()
+        processor.process(parameters: parameters) { [weak self] _, error in
+            guard let self else { return }
+            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
+            self.lock.lock()
+            self.lastLatencyMs = ms
+            let stillCurrent = self.active && generation == self.generation
+            self.lock.unlock()
+            self.onTiming?(ms)
+            if error == nil, stillCurrent {
+                self.copyAttachments(from: sourceForCompare, to: destination)
+                let now = CACurrentMediaTime()
+                if now - self.lastPairLogAt > 5 {
+                    self.lastPairLogAt = now
+                    print(String(format: "fi: interpolated %.2f ms (sad %.3f)", ms, sad))
+                }
+                self.onOutput?(Output(interpolated: destination, real: sourceForCompare,
+                                      interpolatedPTS: destinationPTS, realPTS: pts,
+                                      realReceivedAt: receivedAt))
+            } else {
+                if let error { print("fi: process failed: \(error)") }
+                self.onRealOnly?(sourceForCompare, pts, receivedAt)
+            }
+            self.finish(generation: generation)
+        }
+    }
+
+    private func currentProcessor() -> VTFrameProcessor? {
+        lock.lock()
+        defer { lock.unlock() }
+        return processor
+    }
+
+    private func finish(generation: Int) {
+        var next: (CVPixelBuffer, CMTime, CFTimeInterval, CFTimeInterval)?
+        lock.lock()
+        if generation == self.generation {
+            busy = false
+            if let queuedFrame {
+                next = queuedFrame
+                self.queuedFrame = nil
+                busy = true
+            }
+        }
+        lock.unlock()
+        if let next {
+            queue.async { [weak self] in
+                self?.process(next.0, pts: next.1, decodedAt: next.2,
+                              receivedAt: next.3, generation: generation)
+            }
+        }
+    }
+
+    private func makePool(_ attributes: [String: Any], label: String) -> CVPixelBufferPool? {
+        guard !attributes.isEmpty else {
+            print("fi: \(label) attributes empty")
+            return nil
+        }
+        var pool: CVPixelBufferPool?
+        let poolAttributes: [String: Any] = [
+            kCVPixelBufferPoolMinimumBufferCountKey as String: 4,
+        ]
+        let result = CVPixelBufferPoolCreate(kCFAllocatorDefault,
+                                             poolAttributes as CFDictionary,
+                                             attributes as CFDictionary,
+                                             &pool)
+        if result != kCVReturnSuccess || pool == nil {
+            print("fi: \(label) pool create failed \(result)")
+            return nil
+        }
+        return pool
+    }
+
+    private func destinationBuffer() -> CVPixelBuffer? {
+        lock.lock()
+        let pool = destinationPool
+        lock.unlock()
+        guard let pool else { return nil }
+        var pixelBuffer: CVPixelBuffer?
+        let aux: [String: Any] = [
+            kCVPixelBufferPoolAllocationThresholdKey as String: 8,
+        ]
+        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
+            kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
+        guard result == kCVReturnSuccess else { return nil }
+        return pixelBuffer
+    }
+
+    /// The decoder already produces an IOSurface-backed 1920×1080 420v buffer. Copying it
+    /// through the source pool costs a full-frame memcpy on every submit, so use it directly
+    /// when it has the advertised geometry/format; the destination pool still supplies the
+    /// hardware-aligned output buffer that must be 1088-row padded.
+    private func adaptSource(_ source: CVPixelBuffer) -> CVPixelBuffer? {
+        if CVPixelBufferGetPixelFormatType(source) == format,
+           CVPixelBufferGetWidth(source) == width,
+           CVPixelBufferGetHeight(source) == height,
+           CVPixelBufferGetBytesPerRowOfPlane(source, 0) >= width {
+            return source
+        }
+        lock.lock()
+        let pool = sourcePool
+        lock.unlock()
+        guard let pool else { return nil }
+        var pixelBuffer: CVPixelBuffer?
+        let aux: [String: Any] = [
+            kCVPixelBufferPoolAllocationThresholdKey as String: 8,
+        ]
+        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
+            kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
+        guard result == kCVReturnSuccess, let pixelBuffer else { return nil }
+        guard copy420(source, to: pixelBuffer) else { return nil }
+        copyAttachments(from: source, to: pixelBuffer)
+        return pixelBuffer
+    }
+
+    private func copy420(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
+        guard CVPixelBufferGetPixelFormatType(source) == format,
+              CVPixelBufferGetPixelFormatType(destination) == format else { return false }
+        CVPixelBufferLockBaseAddress(source, .readOnly)
+        CVPixelBufferLockBaseAddress(destination, [])
+        defer {
+            CVPixelBufferUnlockBaseAddress(destination, [])
+            CVPixelBufferUnlockBaseAddress(source, .readOnly)
+        }
+        for plane in 0..<2 {
+            guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
+                  let dst = CVPixelBufferGetBaseAddressOfPlane(destination, plane) else { return false }
+            let rows = plane == 0 ? height : height / 2
+            let srcStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
+            let dstStride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane)
+            let bytes = min(width, min(srcStride, dstStride))
+            for row in 0..<rows {
+                memcpy(dst.advanced(by: row * dstStride), src.advanced(by: row * srcStride), bytes)
+            }
+        }
+        return true
+    }
+
+    private func copyAttachments(from source: CVPixelBuffer, to destination: CVPixelBuffer) {
+        let keys: [CFString] = [
+            kCVImageBufferYCbCrMatrixKey,
+            kCVImageBufferTransferFunctionKey,
+            kCVImageBufferColorPrimariesKey,
+            kCVImageBufferChromaLocationTopFieldKey,
+        ]
+        for key in keys {
+            if let value = CVBufferCopyAttachment(source, key, nil) {
+                CVBufferSetAttachment(destination, key, value, .shouldPropagate)
+            }
+        }
+    }
+
+    private func lumaSAD(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
+        guard CVPixelBufferGetWidth(a) == width, CVPixelBufferGetHeight(a) == height,
+              CVPixelBufferGetWidth(b) == width, CVPixelBufferGetHeight(b) == height,
+              CVPixelBufferGetPixelFormatType(a) == format,
+              CVPixelBufferGetPixelFormatType(b) == format else { return 1 }
+        CVPixelBufferLockBaseAddress(a, .readOnly)
+        CVPixelBufferLockBaseAddress(b, .readOnly)
+        defer {
+            CVPixelBufferUnlockBaseAddress(b, .readOnly)
+            CVPixelBufferUnlockBaseAddress(a, .readOnly)
+        }
+        guard let pa = CVPixelBufferGetBaseAddressOfPlane(a, 0),
+              let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return 1 }
+        let strideA = CVPixelBufferGetBytesPerRowOfPlane(a, 0)
+        let strideB = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
+        let grid = 12
+        var sum = 0
+        for gy in 0..<grid {
+            let y = min(height - 1, gy * height / grid)
+            for gx in 0..<grid {
+                let x = min(width - 1, gx * width / grid)
+                let va = Int(pa.load(fromByteOffset: y * strideA + x, as: UInt8.self))
+                let vb = Int(pb.load(fromByteOffset: y * strideB + x, as: UInt8.self))
+                sum += abs(va - vb)
+            }
+        }
+        return Double(sum) / Double(grid * grid * 255)
+    }
+}
```

### New file: `Sources/FramePlanning/FrameGenerationPlan.swift`

```diff
diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
new file mode 100644
index 0000000..36aff90
--- /dev/null
+++ b/Sources/FramePlanning/FrameGenerationPlan.swift
@@ -0,0 +1,44 @@
+import Foundation
+
+/// Pure policy for the optional 60→120 Hz frame-generation path.
+///
+/// The source is 60 fps: one interpolation call per 16.67 ms input frame is enough for
+/// `[T(n-0.5), T(n)]`. The presenter's budget is therefore one source interval, not one
+/// display beat. This type deliberately has no VideoToolbox dependency so the policy is
+/// testable without an ANE.
+public struct FrameGenerationPlan {
+    public static let minimumRefreshHz = 100.0
+    public static let maximumInputGap: CFTimeInterval = 0.050
+    public static let sceneCutThreshold = 0.15
+
+    /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
+    /// 120 Hz beat lets an 8.31–8.34 ms tick through while still rejecting a duplicate present
+    /// at the same target timestamp (0 ms).
+    public static let frameGenerationBeatAllowance = 0.85
+
+    public static func isActive(enabled: Bool, refreshHz: Double) -> Bool {
+        enabled && refreshHz >= minimumRefreshHz - 0.5
+    }
+
+    public static func midpoint(previous: CFTimeInterval, current: CFTimeInterval) -> CFTimeInterval {
+        (previous + current) * 0.5
+    }
+
+    public static func outputInterval(refreshHz: Double) -> CFTimeInterval {
+        1.0 / max(refreshHz, 1)
+    }
+
+    public static func frameGenerationInterval(refreshHz: Double) -> CFTimeInterval {
+        frameGenerationBeatAllowance / max(refreshHz, 1)
+    }
+
+    /// A gap longer than 50 ms means a missing source frame; a large SAD means a hard cut.
+    /// Both cases must bypass interpolation rather than blending unrelated pictures.
+    public static func shouldInterpolate(previous: CFTimeInterval,
+                                         current: CFTimeInterval,
+                                         sad: Double) -> Bool {
+        guard current > previous else { return false }
+        guard current - previous <= maximumInputGap else { return false }
+        return sad <= sceneCutThreshold
+    }
+}
```

### New file: `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
new file mode 100644
index 0000000..f2f2dfa
--- /dev/null
+++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
@@ -0,0 +1,44 @@
+import XCTest
+@testable import FramePlanning
+
+final class FrameGenerationPlanTests: XCTestCase {
+    func testActiveOnlyOnHighRefreshPanel() {
+        XCTAssertFalse(FrameGenerationPlan.isActive(enabled: true, refreshHz: 60))
+        XCTAssertTrue(FrameGenerationPlan.isActive(enabled: true, refreshHz: 120))
+        XCTAssertFalse(FrameGenerationPlan.isActive(enabled: false, refreshHz: 120))
+    }
+
+    func testMidpointIsHalfwayBetweenSourceFrames() {
+        XCTAssertEqual(FrameGenerationPlan.midpoint(previous: 100, current: 116.67),
+                       108.335, accuracy: 1e-9)
+    }
+
+    func testOutputBeatAt120Hz() {
+        XCTAssertEqual(FrameGenerationPlan.outputInterval(refreshHz: 120), 1.0 / 120.0, accuracy: 1e-9)
+    }
+
+    func testFrameGenerationIntervalAllowsProMotionJitter() {
+        XCTAssertEqual(FrameGenerationPlan.frameGenerationInterval(refreshHz: 120),
+                       0.85 / 120.0, accuracy: 1e-12)
+        XCTAssertLessThan(FrameGenerationPlan.frameGenerationInterval(refreshHz: 120),
+                          FrameGenerationPlan.outputInterval(refreshHz: 120))
+    }
+
+    func testNormalStaticGapInterpolates() {
+        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                            current: 1.016,
+                                                            sad: 0.01))
+    }
+
+    func testPacketLossBypassesInterpolation() {
+        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                             current: 1.080,
+                                                             sad: 0.01))
+    }
+
+    func testSceneCutBypassesInterpolation() {
+        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                             current: 1.016,
+                                                             sad: 0.30))
+    }
+}
```

Evidence also includes `final-tolerance.log` for the post-tolerance real run.

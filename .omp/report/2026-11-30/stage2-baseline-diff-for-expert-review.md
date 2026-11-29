# Stage 2 未提交基线：供专家 review 的完整代码 diff

日期：2026-11-30  
用途：按用户要求，不跑独立 review agent；把当前未提交的代码 diff 原样交给专家审阅。本版已包含专家上一轮指出的 generation、lazy 初始化、ready 深度、no-drawable 重试、commit 时间戳与 IRAP 门控修复。

## 1. 范围

- 包含：`Sources/`、`Tests/` 下所有未提交改动与新增文件。
- 排除：`.omp/report/**`、`plans/**`、`vendor/chiaki-ng`、二进制/图片、`source-backbone-bundle.md`。
- 基线：`dd7139d`（main）。未提交 commit。

## 2. 本次重点

1. 低延迟 present loop 与 slot 生命周期：`Renderer.swift`、`ReadyTexturePool.swift`、`FramePlanning/{ReadySlotRing,SlotLifecycle,LowLatencyPacer,StallWatchdog}.swift`。
2. 解码器恢复：`HEVCDecoder.swift` + `FramePlanning/DecoderRecoveryPolicy.swift`；`-12909` 连续失败后重建 VT session，并用 IRAP 门控避免把 P 帧喂给空 DPB。
3. Stage 0 遥测与 HUD：`Stage0Trace.swift`、`StagePhaseTiming.swift`、`HUDView.swift`。
4. 测试：`Tests/FramePlanningTests/` 下新增/更新的 9 个测试文件。

## 3. diff --stat

```text
 Sources/PS5Stream/HEVCDecoder.swift   |  49 +++-
 Sources/PS5Stream/HUDView.swift       |  10 +-
 Sources/PS5Stream/Renderer.swift      | 442 ++++++++++++++++++++++++++++++----
 Sources/PS5Stream/SettingsPanel.swift |   9 +-
 Sources/PS5Stream/StreamClient.swift  |  17 +-
 Sources/PS5Stream/main.swift          |  87 ++++---
 6 files changed, 519 insertions(+), 95 deletions(-)
```

## 4. Tracked code diff

```diff
diff --git a/Sources/PS5Stream/HEVCDecoder.swift b/Sources/PS5Stream/HEVCDecoder.swift
index e1515ba..36e5c50 100644
--- a/Sources/PS5Stream/HEVCDecoder.swift
+++ b/Sources/PS5Stream/HEVCDecoder.swift
@@ -4,13 +4,18 @@ import CoreMedia
 import Foundation
 import QuartzCore
 import VideoToolbox
+import FramePlanning
 
 final class HEVCDecoder {
-    var onFrame: ((CVPixelBuffer, CFTimeInterval) -> Void)?
+    var onNeedsKeyframe: (() -> Void)?
+    var onFrame: ((CVPixelBuffer, CFTimeInterval, CFTimeInterval) -> Void)?
     private(set) var lastDecodeMs = 0.0
     private(set) var samplesIn = 0
     private(set) var framesOut = 0
     private var loggedFormat = false
+    private var recovery = DecoderRecoveryPolicy()
+    private var lastErrorLogAt: CFTimeInterval = 0
+    private var suppressedErrors = 0
 
     private var vps: Data?, sps: Data?, pps: Data?
     private var format: CMVideoFormatDescription?
@@ -85,9 +90,10 @@ final class HEVCDecoder {
     }
 
     /// Returns false when the frame could not be decoded (the caller then asks for a keyframe).
-    func decode(_ buf: UnsafeBufferPointer<UInt8>) -> Bool {
+    func decode(_ buf: UnsafeBufferPointer<UInt8>, receivedAt: CFTimeInterval = 0) -> Bool {
         var sample = Data()
         var paramsChanged = false
+        var hasIRAP = false
         for nal in nalUnits(buf) {
             let type = (nal[0] >> 1) & 0x3f
             switch type {
@@ -97,6 +103,7 @@ final class HEVCDecoder {
                 if type == 33, sps != d { sps = d; paramsChanged = true }
                 if type == 34, pps != d { pps = d; paramsChanged = true }
             case 0..<32:  // picture data
+                if (16...21).contains(type) { hasIRAP = true }
                 var len = UInt32(nal.count).bigEndian
                 withUnsafeBytes(of: &len) { sample.append(contentsOf: $0) }
                 sample.append(nal)
@@ -104,6 +111,10 @@ final class HEVCDecoder {
                 break  // AUD, SEI etc.
             }
         }
+        if recovery.awaitingKeyframe && !hasIRAP {
+            if paramsChanged || session == nil { _ = rebuildSession() }
+            return false
+        }
         if paramsChanged || (session == nil && vps != nil) {
             guard rebuildSession() else { return false }
         }
@@ -140,6 +151,8 @@ final class HEVCDecoder {
                 let decodedAt = CACurrentMediaTime()
                 ok = true
                 guard let self else { return }
+                self.recovery.noteIRAP()
+                self.recovery.recordSuccess()
                 self.framesOut += 1
                 if !self.loggedFormat {
                     self.loggedFormat = true
@@ -149,13 +162,39 @@ final class HEVCDecoder {
                     let prim = CVBufferCopyAttachment(image, kCVImageBufferColorPrimariesKey, nil) as? String ?? "none"
                     print("decoder: first frame \(CVPixelBufferGetWidth(image))x\(CVPixelBufferGetHeight(image)) format '\(code)' transfer \(tf) primaries \(prim)")
                 }
-                self.onFrame?(image, decodedAt)
+                self.onFrame?(image, decodedAt, receivedAt)
             } else if status != noErr {
-                print("decoder: frame error \(status)")
+                self?.logDecodeError(status)
             }
         }
         lastDecodeMs = (CACurrentMediaTime() - t0) * 1000
-        if status == kVTInvalidSessionErr { self.session = nil }
+        var needKeyframe = false
+        if status == kVTInvalidSessionErr {
+            self.session = nil
+            recovery.beginAwaitingKeyframe()
+            needKeyframe = true
+        }
+        if status != noErr || !ok {
+            if recovery.recordFailure(now: CACurrentMediaTime()) {
+                print("decoder: rebuilding session after repeated failures")
+                _ = rebuildSession()
+                recovery.beginAwaitingKeyframe()
+                needKeyframe = true
+            }
+        }
+        if needKeyframe { onNeedsKeyframe?() }
         return status == noErr && ok
     }
+
+    private func logDecodeError(_ status: OSStatus) {
+        let now = CACurrentMediaTime()
+        if now - lastErrorLogAt >= 1 {
+            let suffix = suppressedErrors > 0 ? " (suppressed \(suppressedErrors))" : ""
+            print("decoder: frame error \(status)\(suffix)")
+            lastErrorLogAt = now
+            suppressedErrors = 0
+        } else {
+            suppressedErrors += 1
+        }
+    }
 }
diff --git a/Sources/PS5Stream/HUDView.swift b/Sources/PS5Stream/HUDView.swift
index 0ed643c..a28de21 100644
--- a/Sources/PS5Stream/HUDView.swift
+++ b/Sources/PS5Stream/HUDView.swift
@@ -18,6 +18,7 @@ struct HUDMetrics {
     var frameTimes: [Double]
     var frameGen: String = "—"
     var superRes: String = "—"
+    var latencyMode: String = "VSync"
 }
 
 final class HUDView: NSView {
@@ -86,9 +87,12 @@ final class HUDView: NSView {
         } ?? String(format: "GPU %.2f ms · —", metrics.gpuMs)
         detail.stringValue = String(format: "%@ · CPU %.0f%% · MEM %.0f MB",
                                    gpu, metrics.cpuPercent, metrics.memoryMB)
-        frameLine.stringValue = String(format: "Frame %.1f ms · Decode→Present %.0f/%.0f ms",
-                                       metrics.frameMs, metrics.latencyP50, metrics.latencyP95)
-        future.stringValue = "Frame Gen \(metrics.frameGen) · Super Res \(metrics.superRes) · Input→Photon —"
+        let latency = metrics.latencyP50 > 0
+            ? String(format: "%.0f/%.0f", metrics.latencyP50, metrics.latencyP95)
+            : "—/—"
+        frameLine.stringValue = String(format: "Frame %.1f ms · Latency (Dec→Screen) P50/P95 %@ ms",
+                                       metrics.frameMs, latency)
+        future.stringValue = "Latency: \(metrics.latencyMode)"
         graph.values = metrics.frameTimes
     }
 
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index f17c514..583f30a 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -67,6 +67,10 @@ fragment float4 pfrag(VOut in [[stage_in]],
     }
     return float4(max(c.rgb, 0.0), 1.0);
 }
+fragment float4 copyfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
+    constexpr sampler s(filter::nearest, address::clamp_to_edge);
+    return float4(src.sample(s, in.uv).rgb, 1.0);
+}
 """
 
 private struct Uniforms {
@@ -95,6 +99,7 @@ final class RenderView: NSView {
     private var textureCache: CVMetalTextureCache!
     private var pipeline: MTLRenderPipelineState!
     private var presentPipeline: MTLRenderPipelineState!
+    private var copyPipeline: MTLRenderPipelineState!
     private var displayLink: CADisplayLink?
     private var activity: NSObjectProtocol?
     private var occlusionObserver: NSObjectProtocol?
@@ -110,6 +115,7 @@ final class RenderView: NSView {
     private var cachedHasWindow = false
     private var cachedScale: CGFloat = 2
     private var cachedMaxFPS: Double = 60
+    private var cachedDrawableSize: (width: Int, height: Int) = (0, 0)
     private var warnedFormat = false
     private var warnedCleaner = false
     private let lock = NSLock()
@@ -117,14 +123,30 @@ final class RenderView: NSView {
     private struct QueuedFrame {
         let buffer: CVPixelBuffer
         let decodeAt: CFTimeInterval
+        let trace: FrameTrace
         var emittedAt: CFTimeInterval = 0
         var submittedAt: CFTimeInterval { decodeAt }
     }
+    private struct ReadyFrame {
+        var frame: QueuedFrame
+        let slot: ReadyTexturePool.Slot
+        let out: (width: Int, height: Int)
+        let view: (x: Int, y: Int, width: Int, height: Int)
+    }
     /// Decoded frames waiting for a screen refresh. Wi-Fi delivers frames in bursts, so keeping
     /// only the newest one threw away the first of every pair; a short queue shows both on
     /// successive refreshes instead. Capped so a slow display can't build up latency.
     private var pending: [QueuedFrame] = []
     private let queueLimit = 3
+    private var ready: [ReadyFrame] = []
+    private let readyPool: ReadyTexturePool
+    private let preRenderWake = DispatchSemaphore(value: 0)
+    private let presentWake = DispatchSemaphore(value: 0)
+    private lazy var presentQueue = DispatchQueue(label: "ps5stream.present", qos: .userInteractive)
+    private var lowLatencyPacer = LowLatencyPacer()
+    private(set) var lowLatency = ProcessInfo.processInfo.environment["PS5STREAM_SYNC_OFF"] == "1"
+        || UserDefaults.standard.bool(forKey: "lowLatency")
+    private lazy var preRenderQueue = DispatchQueue(label: "ps5stream.prerender", qos: .userInteractive)
     private var queuePeak = 0
     private var frameGapSince: CFTimeInterval = 0
     private var maxFrameGapMs = 0.0
@@ -153,6 +175,14 @@ final class RenderView: NSView {
     private var presentationGate = PresentationGate()
     private var lastNoPendingSample = 0
     private var lastThrottleSample = 0
+    private var pacerHolds = 0
+    private var lastPacerHoldSample = 0
+    private let stallWatchdog = StallWatchdog()
+    private var lastPresentProgressAt = CACurrentMediaTime()
+    private var watchdogWakes = 0
+    private var lastCBStatus = "none"
+    private var lastCBError = "none"
+    private var lastPresentCallbacksSample = 0
     private var cbCommitted = 0
     private var cbCompleted = 0
     private var cbStatusErrors = 0
@@ -211,16 +241,19 @@ final class RenderView: NSView {
     private(set) var ticks = 0, taken = 0, noDrawable = 0
 
     override init(frame: NSRect) {
+        readyPool = ReadyTexturePool(device: device, capacity: 2)
         super.init(frame: frame)
         CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
 
         metalLayer.device = device
         metalLayer.pixelFormat = .rgba16Float
+        print("render: pixel format rgba16f")
         metalLayer.framebufferOnly = true
         metalLayer.isOpaque = true
         metalLayer.contentsGravity = .resize
         metalLayer.maximumDrawableCount = 3
         metalLayer.allowsNextDrawableTimeout = true
+        metalLayer.displaySyncEnabled = !lowLatency
         metalLayer.backgroundColor = NSColor.black.cgColor
         metalLayer.wantsExtendedDynamicRangeContent = false
         metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
@@ -237,6 +270,11 @@ final class RenderView: NSView {
         ppd.fragmentFunction = lib.makeFunction(name: "pfrag")
         ppd.colorAttachments[0].pixelFormat = metalLayer.pixelFormat
         presentPipeline = try! device.makeRenderPipelineState(descriptor: ppd)
+        let cpd = MTLRenderPipelineDescriptor()
+        cpd.vertexFunction = lib.makeFunction(name: "vmain")
+        cpd.fragmentFunction = lib.makeFunction(name: "copyfrag")
+        cpd.colorAttachments[0].pixelFormat = metalLayer.pixelFormat
+        copyPipeline = try! device.makeRenderPipelineState(descriptor: cpd)
 
         wantsLayer = true
         layer = metalLayer
@@ -249,6 +287,8 @@ final class RenderView: NSView {
         heartbeat.resume()
         heartbeatTimer = heartbeat
         startRenderLoop()
+        startPreRenderLoop()
+        startPresentLoop()
     }
 
     required init?(coder: NSCoder) { fatalError() }
@@ -262,6 +302,8 @@ final class RenderView: NSView {
         renderStop = true
         lock.unlock()
         renderWake.signal()
+        presentWake.signal()
+        preRenderWake.signal()
     }
 
     override var isOpaque: Bool { true }
@@ -285,6 +327,7 @@ final class RenderView: NSView {
     }
 
     private func fullScreenChanged() {
+        print("window: fullScreen \(isFullScreen) frame \(window?.frame ?? .zero) view \(bounds)")
         window?.invalidateCursorRects(for: self)
         if isFullScreen {
             NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
@@ -316,12 +359,152 @@ final class RenderView: NSView {
             }
         }
     }
+    private func startPreRenderLoop() {
+        preRenderQueue.async { [weak self] in
+            while true {
+                guard let self else { return }
+                self.preRenderWake.wait()
+                while self.preRenderWake.wait(timeout: .now()) == .success {}
+                self.lock.lock()
+                if self.renderStop { self.lock.unlock(); return }
+                let hasPending = !self.pending.isEmpty
+                let out = self.cachedDrawableSize
+                let can = self.cachedHasWindow
+                self.lock.unlock()
+                guard can, hasPending, out.width > 0, out.height > 0 else { continue }
+                self.lock.lock()
+                let readyDepth = self.ready.count
+                self.lock.unlock()
+                guard readyDepth == 0 else { continue }
+                guard self.readyPool.ensure(width: out.width, height: out.height,
+                                            format: .rgba16Float),
+                      let slot = self.readyPool.borrow() else { continue }
+                self.lock.lock()
+                guard !self.pending.isEmpty else {
+                    self.lock.unlock()
+                    self.releaseSlot(slot)
+                    continue
+                }
+                var frame = self.pending.removeFirst()
+                self.lock.unlock()
+                frame.emittedAt = CACurrentMediaTime()
+                if let readyFrame = self.preRender(frame: frame, slot: slot, out: out) {
+                    self.lock.lock()
+                    self.ready.append(readyFrame)
+                    self.readyPool.markReadyForPresent(slot)
+                    let low = self.lowLatency
+                    self.lock.unlock()
+                    if low { self.presentWake.signal() }
+                } else {
+                    self.releaseSlot(slot)
+                }
+                self.lock.lock()
+                let more = !self.pending.isEmpty
+                self.lock.unlock()
+                if more { self.preRenderWake.signal() }
+            }
+        }
+    }
+    /// Low-latency presenter: decoupled from the decode thread and from CADisplayLink. The
+    /// pre-render worker signals a ready frame; this serial queue acquires the drawable and blits.
+    private func startPresentLoop() {
+        presentQueue.async { [weak self] in
+            while true {
+                guard let self else { return }
+                self.presentWake.wait()
+                while self.presentWake.wait(timeout: .now()) == .success {}
+                self.lock.lock()
+                if self.renderStop { self.lock.unlock(); return }
+                let low = self.lowLatency
+                self.lock.unlock()
+                guard low else { continue }
+                self.presentReadyLoop()
+            }
+        }
+    }
+
+    private func presentReadyLoop() {
+        while true {
+            lock.lock()
+            guard lowLatency, !ready.isEmpty else { lock.unlock(); return }
+            var readyFrame = ready.removeFirst()
+            let now = CACurrentMediaTime()
+            switch lowLatencyPacer.decide(now: now) {
+            case .hold(let until):
+                ready.insert(readyFrame, at: 0)
+                pacerHolds += 1
+                lock.unlock()
+                let delay = max(0, until - now)
+                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) { [weak self] in
+                    self?.presentWake.signal()
+                }
+                return
+            case .commit:
+                break
+            }
+            lock.unlock()
+            readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
+            readyPool.markBorrowedByPresent(readyFrame.slot)
+            readyFrame.frame.emittedAt = now
+            readyFrame.frame.trace.markTick(now)
+            readyFrame.frame.trace.markTarget(now)
+            readyFrame.frame.trace.markDrawableRequested(now)
+            presentLock.lock()
+            guard let drawable = metalLayer.nextDrawable() else {
+                presentLock.unlock()
+                releaseSlot(readyFrame.slot)
+                lock.lock()
+                noDrawable += 1
+                dropped += 1
+                let retry = lowLatency && (!ready.isEmpty || !pending.isEmpty)
+                lock.unlock()
+                if retry {
+                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.002) { [weak self] in
+                        self?.presentWake.signal()
+                    }
+                }
+                return
+            }
+            readyFrame.frame.trace.markDrawableAcquired(CACurrentMediaTime())
+            let rendered = presentReady(readyFrame, drawable: drawable)
+            presentLock.unlock()
+            lock.lock()
+            if rendered {
+                lowLatencyPacer.noteCommitted(CACurrentMediaTime())
+            } else {
+                dropped += 1
+            }
+            lock.unlock()
+        }
+    }
+
+    func setLowLatency(_ on: Bool) {
+        lock.lock()
+        guard on != lowLatency else { lock.unlock(); return }
+        lowLatency = on
+        lock.unlock()
+        UserDefaults.standard.set(on, forKey: "lowLatency")
+        metalLayer.displaySyncEnabled = !on
+        lock.lock()
+        presentationGate.reset()
+        nativeDrainState = NativeDrainPolicy.State()
+        nativeDrainBeats = 0
+        for frame in ready { releaseSlot(frame.slot) }
+        ready.removeAll(keepingCapacity: true)
+        pending.removeAll(keepingCapacity: true)
+        lowLatencyPacer.reset()
+        lock.unlock()
+        if on { presentWake.signal() }
+        print("render: low latency \(on ? "on" : "off")")
+        onSettingsChanged?()
+    }
 
     /// `CADisplayLink` only records the request and wakes the dedicated render queue. Drawable
     /// acquisition and Metal encoding happen on `renderQueue`, never on the main run loop.
     @objc private func displayLinkTick(_ link: CADisplayLink) {
         let now = CACurrentMediaTime()
         let targetAt = link.targetTimestamp
+        Stage0Trace.shared.displayLinkTick(now, timestamp: link.timestamp)
         lock.lock()
         ticks += 1
         renderRequestedAt = now
@@ -339,9 +522,10 @@ final class RenderView: NSView {
                                        duration: CFTimeInterval) {
         lock.lock()
         guard !renderStop, cachedHasWindow else { lock.unlock(); return }
+        guard !lowLatency else { lock.unlock(); return }
         // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
-        // Pacing reads only the display link's target clock: `nextDrawable`/encode jitter after
-        // the fact can no longer steal the next beat.
+        // Pacing reads only the display link's target clock: the present blit after the fact can
+        // no longer steal the next beat.
         let interval = max(1.0 / 60.0, duration)
         if !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: interval) {
             if nativeDrainBeats > 0 {
@@ -352,24 +536,31 @@ final class RenderView: NSView {
                 return
             }
         }
-        guard !pending.isEmpty else {
+        guard !ready.isEmpty else {
             skipNoPending += 1
             lock.unlock()
             return
         }
-        var frame = pending.removeFirst()
-        let backlogAfterPop = pending.count
+        var readyFrame = ready.removeFirst()
+        let backlogAfterPop = ready.count
         lock.unlock()
-        frame.emittedAt = tickAt
+        readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
+        readyPool.markBorrowedByPresent(readyFrame.slot)
+        readyFrame.frame.emittedAt = tickAt
+        readyFrame.frame.trace.markTick(tickAt)
+        readyFrame.frame.trace.markTarget(targetAt)
+        readyFrame.frame.trace.markDrawableRequested(CACurrentMediaTime())
         presentLock.lock()
         guard let drawable = metalLayer.nextDrawable() else {
             presentLock.unlock()
+            releaseSlot(readyFrame.slot)
             lock.lock()
             noDrawable += 1
             lock.unlock()
             return
         }
-        let rendered = renderFrame(frame: frame, drawable: drawable)
+        readyFrame.frame.trace.markDrawableAcquired(CACurrentMediaTime())
+        let rendered = presentReady(readyFrame, drawable: drawable)
         presentLock.unlock()
         lock.lock()
         if rendered {
@@ -418,6 +609,9 @@ final class RenderView: NSView {
         let pixelWidth = max(1, Int((bounds.width * scale).rounded()))
         let pixelHeight = max(1, Int((bounds.height * scale).rounded()))
         let size = CGSize(width: pixelWidth, height: pixelHeight)
+        lock.lock()
+        cachedDrawableSize = (pixelWidth, pixelHeight)
+        lock.unlock()
         if metalLayer.drawableSize != size {
             metalLayer.drawableSize = size
             print("render: drawable \(pixelWidth)×\(pixelHeight) (view \(Int(bounds.width))×\(Int(bounds.height)) @\(scale)x)")
@@ -481,21 +675,26 @@ final class RenderView: NSView {
     override func keyUp(with event: NSEvent) { onKey?(event.keyCode, false) }
 
     /// Decoder thread: never blocks on Metal. Copies the picture into the pending queue.
-    func submit(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval = CACurrentMediaTime()) {
+    func submit(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval = CACurrentMediaTime(),
+                receivedAt: CFTimeInterval = 0) {
         // Stage 0: one-shot decoded-plane dump, armed by V or --dump-frame.
         FrameDump.captureIfArmed(pixelBuffer)
-        enqueue(pixelBuffer, decodeAt: decodeAt)
+        let trace = FrameTrace(receivedAt: receivedAt > 0 ? receivedAt : decodeAt,
+                               decodedAt: decodeAt)
+        Stage0Trace.shared.received(trace.receivedAt)
+        enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace)
     }
 
-    private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval) {
+    private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval, trace: FrameTrace) {
         let now = CACurrentMediaTime()
+        trace.markEnqueued(now)
         lock.lock()
         lastWatchdogDecodeAt = decodeAt
         lastWatchdogEmitAt = now
         if frameGapSince > 0 {
             let gap = (now - frameGapSince) * 1000
             if gap <= 200 {  // a network/FEC stall is not a display-scheduling gap
-                if gap > 25 {
+                if gap > 30 {
                     maxFrameGapMs = max(maxFrameGapMs, gap)
                     frameGapSamples += 1
                     if frameGapSamples % 60 == 1 {
@@ -503,18 +702,28 @@ final class RenderView: NSView {
                         print(String(format: "render: emit gap %.1f ms (max %.1f), input age %.0f ms, queue %d/%d",
                                      gap, maxFrameGapMs, age, pending.count, queueLimit))
                     }
+                    Stage0Trace.shared.event(String(format: "emit gap %.1f ms queue %d", gap, pending.count))
                 }
             }
         }
         frameGapSince = now
         realAgeSamples.append((now - decodeAt) * 1000)
         if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
-        pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, emittedAt: now))
-        while pending.count > queueLimit {
-            pending.removeFirst()
-            dropped += 1
+        pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
+        while pending.count + ready.count > queueLimit {
+            if pending.count > 1 {
+                pending.removeFirst()
+                dropped += 1
+            } else if let old = ready.first {
+                ready.removeFirst()
+                releaseSlot(old.slot)
+                dropped += 1
+            } else {
+                break
+            }
         }
-        queuePeak = max(queuePeak, pending.count)
+        queuePeak = max(queuePeak, pending.count + ready.count)
+        preRenderWake.signal()
         received += 1
         lock.unlock()
     }
@@ -536,18 +745,47 @@ final class RenderView: NSView {
         let noPending = skipNoPending
         let throttled = skipThrottle
         let failures = [failDescribe, failTexture, failCommandBuffer, failEncoder]
+        let readyCount = ready.count
+        let available = readyPool.available
+        let low = lowLatency
         let lastRecord = lastStats
         let visible = viewVisible
+        let noDrawableNow = noDrawable
+        let slotState = readyPool.diagnostics()
+        let pacerHoldActive = lowLatencyPacer.holdActive(now: now)
+        let pacerCommittedAt = lowLatencyPacer.committedAt
+        let pacerAgeMs = pacerCommittedAt > 0 ? (now - pacerCommittedAt) * 1000 : 0
+        let cbState = lastCBStatus
+        let cbError = lastCBError
+        let lastProgress = lastPresentProgressAt
+        let stalled = low && (readyCount > 0 || (pendingCount > 0 && available == 0))
+            && stallWatchdog.shouldForceWake(now: now, lastProgressAt: lastProgress)
+        if stalled {
+            lastPresentProgressAt = now
+            watchdogWakes += 1
+        }
         lock.unlock()
+        if stalled {
+            Stage0Trace.shared.event(String(format: "watchdog forced wake ready %d avail %d pending %d cb %d/%d",
+                                            readyCount, available, pendingCount, committed, completed))
+            print(String(format: "render: watchdog forced wake (ready %d, avail %d, pending %d, cb %d/%d)",
+                         readyCount, available, pendingCount, committed, completed))
+            presentWake.signal()
+            preRenderWake.signal()
+            appendWatchdogLog(String(format: "watchdog forced wake ready %d avail %d pending %d cb %d/%d",
+                                     readyCount, available, pendingCount, committed, completed))
+        }
 
         let decodeAge = decode > 0 ? now - decode : 0
         let emitAge = emit > 0 ? now - emit : 0
         let recordAge = now - lastRecord
         let line = String(format:
-            "heartbeat: record age %.1f s, decode age %.1f s, emit age %.1f s, link ticks %d, taken %d, pending %d, visible %@, cb c/e/x %d/%d/%d, present cb/fb %d/%d, throttle/pending %d/%d, fail d/t/c/e %d/%d/%d/%d",
+            "heartbeat: record age %.1f s, decode age %.1f s, emit age %.1f s, link ticks %d, taken %d, pending %d, ready %d, avail %d, low %@, visible %@, cb c/e/x %d/%d/%d, present cb/fb %d/%d, throttle/pending %d/%d, fail d/t/c/e %d/%d/%d/%d, no_drawable %d, slot %@, pacerHold %@, pacerAgeMs %.1f, cbState %@/%@",
             recordAge, decodeAge, emitAge, ticksNow, takenNow, pendingCount,
+            readyCount, available, low ? "yes" : "no",
             visible ? "yes" : "no", committed, completed, statusErrors, presents, fallbacks,
-            throttled, noPending, failures[0], failures[1], failures[2], failures[3])
+            throttled, noPending, failures[0], failures[1], failures[2], failures[3],
+            noDrawableNow, slotState, pacerHoldActive ? "yes" : "no", pacerAgeMs, cbState, cbError)
         try? line.write(toFile: "/tmp/ps5stream.heartbeat", atomically: true, encoding: .utf8)
         if recordAge > 1.5 || decodeAge > 0.5 || emitAge > 0.5 || statusErrors > 0 {
             print(line)
@@ -597,12 +835,14 @@ final class RenderView: NSView {
 
     // MARK: - Drawing
 
-    /// One frame: decoded planes -> Artifact clean-up -> colour conversion into a 1080p
-    /// intermediate, then exactly one Catmull-Rom scale into the drawable's pixel size.
-    /// Returns false when the frame was not committed.
-    private func renderFrame(frame: QueuedFrame, drawable: CAMetalDrawable) -> Bool {
+    /// Pre-render: decoded planes -> Artifact clean-up -> colour conversion into a 1080p
+    /// intermediate, then one Catmull-Rom scale into the ready texture. The display link only
+    /// blits that texture to the drawable.
+    private func preRender(frame: QueuedFrame, slot: ReadyTexturePool.Slot,
+                           out: (width: Int, height: Int)) -> ReadyFrame? {
         let pb = frame.buffer
         let submittedAt = frame.submittedAt
+        frame.trace.markRenderStarted(CACurrentMediaTime())
         lock.lock()
         taken += 1
         let cleaning = cleanup
@@ -615,7 +855,7 @@ final class RenderView: NSView {
             lock.lock()
             failDescribe += 1
             lock.unlock()
-            return false
+            return nil
         }
 
         let srcW = CVPixelBufferGetWidth(pb), srcH = CVPixelBufferGetHeight(pb)
@@ -631,14 +871,14 @@ final class RenderView: NSView {
             lock.lock()
             failTexture += 1
             lock.unlock()
-            return false
+            return nil
         }
         var luma = decodedLuma, chroma = decodedChroma
         guard let cb = queue.makeCommandBuffer() else {
             lock.lock()
             failCommandBuffer += 1
             lock.unlock()
-            return false
+            return nil
         }
 
         // Clean-up runs first, on the decoded planes, so it never works on already-converted RGB.
@@ -664,7 +904,7 @@ final class RenderView: NSView {
             lock.lock()
             failTexture += 1
             lock.unlock()
-            return false
+            return nil
         }
 
         // Pass 1: YCbCr -> encoded RGB at the stream's native 1080p.
@@ -677,7 +917,7 @@ final class RenderView: NSView {
             lock.lock()
             failEncoder += 1
             lock.unlock()
-            return false
+            return nil
         }
         var uniforms = info.uniforms
         decodeEncoder.setRenderPipelineState(pipeline)
@@ -687,8 +927,8 @@ final class RenderView: NSView {
         decodeEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
         decodeEncoder.endEncoding()
 
-        // Pass 2: exactly one high-quality scale into the display drawable, letterboxed to 16:9.
-        let outW = drawable.texture.width, outH = drawable.texture.height
+        // Pass 2: exactly one high-quality scale into the ready texture, letterboxed to 16:9.
+        let outW = out.width, outH = out.height
         var viewW = outW
         var viewH = Int(Double(outW) * Double(srcH) / Double(srcW))
         if viewH > outH {
@@ -698,7 +938,7 @@ final class RenderView: NSView {
         let originX = (outW - viewW) / 2
         let originY = (outH - viewH) / 2
         let presentPass = MTLRenderPassDescriptor()
-        presentPass.colorAttachments[0].texture = drawable.texture
+        presentPass.colorAttachments[0].texture = slot.texture
         presentPass.colorAttachments[0].loadAction = .clear
         presentPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
         presentPass.colorAttachments[0].storeAction = .store
@@ -706,7 +946,7 @@ final class RenderView: NSView {
             lock.lock()
             failEncoder += 1
             lock.unlock()
-            return false
+            return nil
         }
         presentEncoder.setViewport(MTLViewport(
             originX: Double(originX), originY: Double(originY),
@@ -715,8 +955,75 @@ final class RenderView: NSView {
         presentEncoder.setFragmentTexture(presentTexture, index: 0)
         presentEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
         presentEncoder.endEncoding()
-        let out = (outW, outH)
+        let outSize = (outW, outH)
 
+        let mode = "native \(srcH)p60 SDR" + (cleaned ? " clean" : "") + " · Catmull-Rom"
+        cb.addCompletedHandler { [weak self] cb in
+            _ = (lumaRef, chromaRef, pb)  // keep the source frame alive until the GPU is done with it
+            let gpuStart = cb.gpuStartTime
+            let gpuEnd = cb.gpuEndTime
+            // The pre-render latency is decode -> GPU end; presentReady records its own gpu→pres
+            // from the blit command buffer.
+            let readyAt = gpuEnd > 0 ? gpuEnd : CACurrentMediaTime()
+            let ms = gpuEnd > 0 && gpuStart > 0 ? (gpuEnd - gpuStart) * 1000 : 0
+            let latency = (readyAt - submittedAt) * 1000
+            if let self {
+                self.lock.lock()
+                self.cbCompleted += 1
+                self.lastCBStatus = String(describing: cb.status)
+                self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
+                if cb.status != .completed { self.cbStatusErrors += 1 }
+                self.lock.unlock()
+            }
+            self?.telemetryQueue.async { [weak self] in
+                self?.record(gpuMs: ms, latencyMs: latency, mode: mode,
+                             src: (srcW, srcH), out: outSize)
+            }
+        }
+        lock.lock()
+        cbCommitted += 1
+        lock.unlock()
+        readyPool.markInFlightPreRender(slot)
+        frame.trace.markCommitted(CACurrentMediaTime())
+        cb.commit()
+        return ReadyFrame(frame: frame, slot: slot, out: (width: outW, height: outH),
+                          view: (x: originX, y: originY, width: viewW, height: viewH))
+    }
+
+    private func presentReady(_ ready: ReadyFrame, drawable: CAMetalDrawable) -> Bool {
+        guard drawable.texture.width == ready.out.width,
+              drawable.texture.height == ready.out.height else {
+            releaseSlot(ready.slot)
+            return false
+        }
+        guard let cb = queue.makeCommandBuffer() else {
+            lock.lock()
+            failCommandBuffer += 1
+            lock.unlock()
+            releaseSlot(ready.slot)
+            return false
+        }
+        let pass = MTLRenderPassDescriptor()
+        pass.colorAttachments[0].texture = drawable.texture
+        pass.colorAttachments[0].loadAction = .clear
+        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
+        pass.colorAttachments[0].storeAction = .store
+        guard let encoder = cb.makeRenderCommandEncoder(descriptor: pass) else {
+            lock.lock()
+            failEncoder += 1
+            lock.unlock()
+            releaseSlot(ready.slot)
+            return false
+        }
+        encoder.setViewport(MTLViewport(
+            originX: 0, originY: 0,
+            width: Double(ready.out.width), height: Double(ready.out.height),
+            znear: 0, zfar: 1))
+        encoder.setRenderPipelineState(copyPipeline)
+        encoder.setFragmentTexture(ready.slot.texture, index: 0)
+        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
+        encoder.endEncoding()
+        let frame = ready.frame
         lock.lock()
         let targetHz = cachedMaxFPS
         lock.unlock()
@@ -725,13 +1032,23 @@ final class RenderView: NSView {
             let raw = d.presentedTime
             let fallback = raw <= 0
             let at = fallback ? CACurrentMediaTime() : raw
+            frame.trace.markPresented(at, valid: !fallback)
             self?.telemetryQueue.async { [weak self] in
                 guard let self, at > 0 else { return }
                 self.lock.lock()
                 self.presCallbacks += 1
-                if fallback { self.presTimeZeroFallbacks += 1 }
+                if fallback {
+                    self.presTimeZeroFallbacks += 1
+                    Stage0Trace.shared.presentFallback()
+                }
                 if self.lastPresentSampleAt > 0 {
                     let gap = (at - self.lastPresentSampleAt) * 1000
+                    if gap > 25 {
+                        Stage0Trace.shared.event(String(format: "present gap %.1f ms", gap))
+                    }
+                    if gap > 35 {
+                        Stage0Trace.shared.dumpIfStalled("present gap")
+                    }
                     if gap > 0 && gap < 1000 {
                         if self.presentGapSamples.count >= Self.percentileCapacity {
                             self.presentGapSamples.removeFirst()
@@ -747,36 +1064,45 @@ final class RenderView: NSView {
                 self.lock.unlock()
             }
         }
-        let mode = "native \(srcH)p60 SDR" + (cleaned ? " clean" : "") + " · Catmull-Rom"
+        readyPool.markInFlightPresent(ready.slot)
         cb.addCompletedHandler { [weak self] cb in
-            _ = (lumaRef, chromaRef, pb)  // keep the source frame alive until the GPU is done with it
-            let gpuStart = cb.gpuStartTime
-            let gpuEnd = cb.gpuEndTime
-            // A completed handler can run after the drawable is already on screen. Use the GPU's
-            // host-time end stamp for latency; the callback time measures CPU wake-up, not render.
-            let readyAt = gpuEnd > 0 ? gpuEnd : CACurrentMediaTime()
-            let ms = gpuEnd > 0 && gpuStart > 0 ? (gpuEnd - gpuStart) * 1000 : 0
-            let latency = (readyAt - submittedAt) * 1000
+            let end = cb.gpuEndTime > 0 ? cb.gpuEndTime : CACurrentMediaTime()
+            let start = cb.gpuStartTime > 0 ? cb.gpuStartTime : end
+            frame.trace.markGPU(start: start, end: end)
             if let self {
                 self.lock.lock()
+                self.lastCBStatus = String(describing: cb.status)
                 self.cbCompleted += 1
                 if cb.status != .completed { self.cbStatusErrors += 1 }
+                self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
                 self.lock.unlock()
             }
-            self?.telemetryQueue.async { [weak self] in
-                self?.record(gpuMs: ms, latencyMs: latency, mode: mode,
-                             src: (srcW, srcH), out: out)
-            }
+            self?.releaseSlot(ready.slot)
         }
-        // present() before commit() is what hands the drawable to the window server; without it
-        // the frames render into a surface nothing ever displays.
         cb.present(drawable)
+        frame.trace.markPresentCommitted(CACurrentMediaTime())
         lock.lock()
         cbCommitted += 1
+        lastPresentProgressAt = CACurrentMediaTime()
         lock.unlock()
         cb.commit()
         return true
     }
+    private func releaseSlot(_ slot: ReadyTexturePool.Slot) {
+        readyPool.giveBack(slot)
+        preRenderWake.signal()
+    }
+    private func appendWatchdogLog(_ text: String) {
+        let path = NSHomeDirectory() + "/Library/Logs/PS5Stream-watchdog.log"
+        let entry = "\(Date().ISO8601Format()) \(text)\n"
+        if let handle = FileHandle(forWritingAtPath: path) {
+            handle.seekToEndOfFile()
+            handle.write(Data(entry.utf8))
+            try? handle.close()
+        } else {
+            try? entry.write(toFile: path, atomically: true, encoding: .utf8)
+        }
+    }
 
     private func percentilePair(_ values: [Double]) -> String {
         guard !values.isEmpty else { return "—" }
@@ -814,8 +1140,14 @@ final class RenderView: NSView {
         let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
         let noPendingNow = skipNoPending
         let throttleNow = skipThrottle
-        let shownFPS = Double(presented) / dt
-        let gpuAverage = gpuMsSum / Double(presented)
+        let presentCallbacksNow = presCallbacks
+        let shownFPS = Double(max(0, presentCallbacksNow - lastPresentCallbacksSample)) / dt
+        lastPresentCallbacksSample = presentCallbacksNow
+        let modeName = lowLatency ? "Low latency" : "VSync"
+        let pacerHoldNow = pacerHolds
+        let pacerHoldDelta = pacerHoldNow - lastPacerHoldSample
+        lastPacerHoldSample = pacerHoldNow
+        let gpuAverage = gpuMsSum / Double(max(presented, 1))
         let graph = hudFrameTimes
         lock.unlock()
         var line = clock + " " + mode + " | " + String(
@@ -828,8 +1160,11 @@ final class RenderView: NSView {
                        noPendingNow - lastNoPendingSample, throttleNow - lastThrottleSample)
         lastNoPendingSample = noPendingNow
         lastThrottleSample = throttleNow
+        line += String(format: " | pacer_hold %d", pacerHoldDelta)
+        line += " | " + Stage0Trace.shared.summary()
         if !extra.isEmpty { line += " | " + extra }
         let perf = performanceSampler.sample()
+        let screenLatency = Stage0Trace.shared.latencyPair()
         let metrics = HUDMetrics(
             chip: PerformanceSampler.chipName,
             resolution: "1920×1080",
@@ -837,12 +1172,13 @@ final class RenderView: NSView {
             fps: shownFPS,
             gpuMs: gpuAverage,
             gpuPercent: perf.gpuPercent,
-            latencyP50: p50,
-            latencyP95: p95,
+            latencyP50: screenLatency.p50,
+            latencyP95: screenLatency.p95,
             cpuPercent: perf.cpuPercent,
             memoryMB: perf.memoryMB,
             frameMs: graph.last ?? (1000 / max(shownFPS, 1)),
-            frameTimes: graph)
+            frameTimes: graph,
+            latencyMode: modeName)
         DispatchQueue.main.async { [weak self] in
             guard let self else { return }
             self.window?.title = line
diff --git a/Sources/PS5Stream/SettingsPanel.swift b/Sources/PS5Stream/SettingsPanel.swift
index 47d7e80..76907b2 100644
--- a/Sources/PS5Stream/SettingsPanel.swift
+++ b/Sources/PS5Stream/SettingsPanel.swift
@@ -20,6 +20,8 @@ final class SettingsPanel: NSVisualEffectView {
     private let mic = NSButton(checkboxWithTitle: "Microphone", target: nil, action: nil)
     private let vibration = NSSlider(value: 0.2, minValue: 0, maxValue: 1, target: nil, action: nil)
     private let vibrationNote = NSTextField(labelWithString: "")
+    private let lowLatency = NSButton(checkboxWithTitle: "Low latency (tearing)", target: nil, action: nil)
+    private let lowLatencyNote = NSTextField(labelWithString: "")
     private let stream = NSTextField(labelWithString: "1080p60 · SDR")
 
     init(renderView: RenderView) {
@@ -44,7 +46,7 @@ final class SettingsPanel: NSVisualEffectView {
         let header = NSStackView(views: [title, hint, NSView(), close])
         header.alignment = .firstBaseline
 
-        for note in [hudNote, volumeNote, vibrationNote] {
+        for note in [hudNote, volumeNote, vibrationNote, lowLatencyNote] {
             note.font = .systemFont(ofSize: 11)
             note.textColor = .secondaryLabelColor
             note.maximumNumberOfLines = 2
@@ -58,6 +60,7 @@ final class SettingsPanel: NSVisualEffectView {
         cleanup.target = self; cleanup.action = #selector(toggled(_:))
         hud.target = self; hud.action = #selector(toggled(_:))
         mic.target = self; mic.action = #selector(toggled(_:))
+        lowLatency.target = self; lowLatency.action = #selector(toggled(_:))
 
         hudOpacity.target = self; hudOpacity.action = #selector(hudOpacityChanged)
         hudOpacity.isContinuous = true
@@ -93,6 +96,7 @@ final class SettingsPanel: NSVisualEffectView {
             header,
             row("Stream", stream),
             row("Clean-up", cleanup),
+            row("Latency", lowLatency, lowLatencyNote),
             row("Monitor", hud, hudOpacity, hudNote),
             row("Audio", volume, volumeNote, mic),
             row("Controller", vibration, vibrationNote),
@@ -123,6 +127,8 @@ final class SettingsPanel: NSVisualEffectView {
         hud.state = v.hudEnabled ? .on : .off
         hudOpacity.floatValue = Float(v.hudOpacity)
         hudNote.stringValue = String(format: "Opacity %.0f%% · applies live", v.hudOpacity * 100)
+        lowLatency.state = v.lowLatency ? .on : .off
+        lowLatencyNote.stringValue = v.lowLatency ? "On · may tear" : "Default off · VSync"
 
         let level = audioVolume?() ?? 1
         volume.floatValue = level
@@ -145,6 +151,7 @@ final class SettingsPanel: NSVisualEffectView {
         guard let v = renderView else { return }
         switch b {
         case cleanup: v.setCleanup(b.state == .on)
+        case lowLatency: v.setLowLatency(b.state == .on)
         case hud: v.setHUDEnabled(b.state == .on)
         case mic: toggleMic?()
         default: break
diff --git a/Sources/PS5Stream/StreamClient.swift b/Sources/PS5Stream/StreamClient.swift
index bc455cd..4533403 100644
--- a/Sources/PS5Stream/StreamClient.swift
+++ b/Sources/PS5Stream/StreamClient.swift
@@ -80,6 +80,7 @@ private struct DecodeJob {
     let data: Data
     let framesLost: Int32
     let recovered: Bool
+    let receivedAt: CFTimeInterval
 }
 
 /// Serial decode inbox. The chiaki callback only copies bytes into this bounded queue; the
@@ -307,6 +308,7 @@ final class StreamClient {
 
 
     init() {
+        decoder.onNeedsKeyframe = { [weak self] in self?.requestKeyframe(force: true) }
         decodeInbox.onJob = { [weak self] job in self?.process(job) }
         decodeInbox.onNeedsKeyframe = { [weak self] in self?.requestKeyframe() }
         decodeInbox.start(on: decodeQueue)
@@ -335,11 +337,11 @@ final class StreamClient {
     /// H.265 reference chain, so the stream repairs itself instead of losing the rest of the GOP.
     /// Requests are throttled: a burst of corrupt frames must not make the console re-encode
     /// keyframes back to back and spike the bitrate.
-    private func requestKeyframe() {
+    private func requestKeyframe(force: Bool = false) {
         keyframeQueue.async { [weak self] in
             guard let self else { return }
             let now = CACurrentMediaTime()
-            if now - self.lastKeyframeRequestAt < 0.3 { return }
+            if !force, now - self.lastKeyframeRequestAt < 0.3 { return }
             self.lastKeyframeRequestAt = now
             self.withSession { ps_session_request_keyframe($0) }
         }
@@ -421,9 +423,11 @@ final class StreamClient {
                     cfg.user = user
                     cfg.video_cb = { buf, size, lost, recovered, user in
                         let me = Unmanaged<StreamClient>.fromOpaque(user!).takeUnretainedValue()
+                        let receivedAt = CACurrentMediaTime()
                         let started = DispatchTime.now().uptimeNanoseconds
                         let data = buf.map { Data(UnsafeBufferPointer(start: $0, count: size)) } ?? Data()
-                        me.decodeInbox.enqueue(DecodeJob(data: data, framesLost: lost, recovered: recovered))
+                        me.decodeInbox.enqueue(DecodeJob(
+                            data: data, framesLost: lost, recovered: recovered, receivedAt: receivedAt))
                         me.metricsLock.lock()
                         me._videoCallbacks += 1
                         me._bytesReceived += size
@@ -431,6 +435,9 @@ final class StreamClient {
                         me._framesLost += Int(lost)
                         me.recordCallbackDurationLocked(DispatchTime.now().uptimeNanoseconds - started)
                         me.metricsLock.unlock()
+                        if lost > 0 {
+                            Stage0Trace.shared.dumpIfStalled("fec lost \(lost)")
+                        }
                         // Always report success: the decode happens later on the decode queue, so a
                         // failure here would be blamed on the wrong access unit and would drop a
                         // perfectly good frame (or the IDR that repairs the chain). A failure asks
@@ -567,7 +574,9 @@ final class StreamClient {
         if job.recovered, job.framesLost == 0 {
             metricsLock.lock(); _recoveredOnly += 1; metricsLock.unlock()
         }
-        let ok = job.data.withUnsafeBytes { decoder.decode($0.bindMemory(to: UInt8.self)) }
+        let ok = job.data.withUnsafeBytes {
+            decoder.decode($0.bindMemory(to: UInt8.self), receivedAt: job.receivedAt)
+        }
         if !ok {
             metricsLock.lock()
             _decodeFailures += 1
diff --git a/Sources/PS5Stream/main.swift b/Sources/PS5Stream/main.swift
index 62d42c9..7e86e69 100644
--- a/Sources/PS5Stream/main.swift
+++ b/Sources/PS5Stream/main.swift
@@ -11,6 +11,7 @@
 import AVFoundation
 import AppKit
 import CoreGraphics
+import QuartzCore
 import GameController
 
 private func builtInScreen() -> NSScreen? {
@@ -38,6 +39,7 @@ struct Options {
     var fullscreen = true
 
     var builtinScreen = false
+    var testOverlayScreen: Int?
     var dumpFrame = false
     var hudEnabled = (UserDefaults.standard.object(forKey: "hudEnabled") as? NSNumber)?.boolValue ?? true
     var hudOpacity = (UserDefaults.standard.object(forKey: "hudOpacity") as? NSNumber)?.doubleValue ?? 0.35
@@ -53,6 +55,7 @@ struct Options {
             case "--verbose": verbose = true
             case "--screen":
                 if it.next() == "builtin" { builtinScreen = true }
+            case "--test-overlay": testOverlayScreen = it.next().flatMap(Int.init)
             case "--bitrate": bitrate = it.next().flatMap { UInt32($0) } ?? bitrate
             case "--seconds": seconds = it.next().flatMap { Double($0) }
             case "--test-feedback": testFeedback = true
@@ -152,34 +155,53 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
         view.setHUDOpacity(options.hudOpacity)
         if options.dumpFrame { view.armFrameDump() }
         let container = VideoContainer(video: view)
-        window = NSWindow(
-            contentRect: NSRect(x: 0, y: 0, width: 1512, height: 850),
-            styleMask: [.titled, .closable, .resizable, .miniaturizable],
-            backing: .buffered, defer: false)
-        window.title = "PS5Stream"
-        window.contentView = container
-        installMenu(settings: container)
-        window.collectionBehavior = [.fullScreenPrimary]
-        if options.builtinScreen, let screen = builtInScreen() {
-            let size = NSSize(width: 1512, height: 850)
-            let frame = NSRect(x: screen.frame.midX - size.width / 2,
-                               y: screen.frame.midY - size.height / 2,
-                               width: size.width, height: size.height)
-            window.setFrame(frame, display: false)
-            print("window: testing on built-in display \(screen.localizedName)")
-        } else {
-            window.center()
+        if let index = options.testOverlayScreen {
+            if NSScreen.screens.indices.contains(index) {
+                let screen = NSScreen.screens[index]
+                window = NSWindow(contentRect: screen.frame, styleMask: [.borderless],
+                                  backing: .buffered, defer: false)
+                window.title = "PS5Stream test overlay"
+                window.contentView = container
+                window.level = .floating
+                window.ignoresMouseEvents = true
+                window.collectionBehavior = [.canJoinAllSpaces, .stationary]
+                window.setFrame(screen.frame, display: false)
+                window.orderFrontRegardless()
+                print("window: test overlay \(index) on \(screen.localizedName)")
+            } else {
+                print("window: no screen \(index); using the normal window")
+            }
         }
-        window.makeKeyAndOrderFront(nil)
-        window.makeFirstResponder(view)
-        NSApp.activate(ignoringOtherApps: true)
-        if options.fullscreen && !options.testFeedback {
-            // Let AppKit finish ordering the window before asking for a fullscreen space. Asking in
-            // the same run-loop turn can leave a normal 16:9 window at the visible-frame size.
-            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
-                guard let self else { return }
-                NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
-                self.window.toggleFullScreen(nil)
+        if window == nil {
+            window = NSWindow(
+                contentRect: NSRect(x: 0, y: 0, width: 1512, height: 850),
+                styleMask: [.titled, .closable, .resizable, .miniaturizable],
+                backing: .buffered, defer: false)
+            window.title = "PS5Stream"
+            window.contentView = container
+            installMenu(settings: container)
+            window.collectionBehavior = [.fullScreenPrimary]
+            if options.builtinScreen, let screen = builtInScreen() {
+                let size = NSSize(width: 1512, height: 850)
+                let frame = NSRect(x: screen.frame.midX - size.width / 2,
+                                   y: screen.frame.midY - size.height / 2,
+                                   width: size.width, height: size.height)
+                window.setFrame(frame, display: false)
+                print("window: testing on built-in display \(screen.localizedName)")
+            } else {
+                window.center()
+            }
+            window.makeKeyAndOrderFront(nil)
+            window.makeFirstResponder(view)
+            NSApp.activate(ignoringOtherApps: true)
+            if options.fullscreen && !options.testFeedback {
+                // Let AppKit finish ordering the window before asking for a fullscreen space. Asking in
+                // the same run-loop turn can leave a normal 16:9 window at the visible-frame size.
+                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
+                    guard let self else { return }
+                    NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
+                    self.window.toggleFullScreen(nil)
+                }
             }
         }
 
@@ -207,7 +229,9 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
             fail("No paired console found. Pair the PS5 in chiaki-ng first.")
         }
         client.verbose = options.verbose
-        client.decoder.onFrame = { [weak view] pb, decodedAt in view?.submit(pb, decodeAt: decodedAt) }
+        client.decoder.onFrame = { [weak view] pb, decodedAt, receivedAt in
+            view?.submit(pb, decodeAt: decodedAt, receivedAt: receivedAt)
+        }
         client.onQuit = { [weak self] reason in
             guard let self else { return }
             // The PS5 keeps the previous session busy for a few seconds after it ends.
@@ -236,7 +260,12 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
             }
             self.input.key(code, down: down)
         }
-        input.onChange = { [weak self] state in self?.client.send(state) }
+        input.onChange = { [weak self] state in
+            guard let self else { return }
+            let started = CACurrentMediaTime()
+            self.client.send(state)
+            Stage0Trace.shared.inputSend((CACurrentMediaTime() - started) * 1000)
+        }
         settingsPanel?.micLive = { [weak self] in self.map { !$0.client.micMuted } }
         settingsPanel?.toggleMic = { [weak self] in self?.client.toggleMic() }
         settingsPanel?.audioVolume = { [weak self] in self?.client.audioVolume }
```

## 5. New code files

### `Sources/FramePlanning/LowLatencyPacer.swift`

```diff
diff --git a/Sources/FramePlanning/LowLatencyPacer.swift b/Sources/FramePlanning/LowLatencyPacer.swift
new file mode 100644
index 0000000..91d9301
--- /dev/null
+++ b/Sources/FramePlanning/LowLatencyPacer.swift
@@ -0,0 +1,44 @@
+import Foundation
+
+/// Guards the low-latency presenter against Wi-Fi frame pairs. A frame that arrives less than
+/// 10 ms after the previous commit is held until one 120 Hz beat has passed; a normally spaced
+/// 60 fps frame (15–17 ms) commits immediately.
+public struct LowLatencyPacer: Equatable, Sendable {
+    public enum Decision: Equatable, Sendable {
+        case commit
+        case hold(until: CFTimeInterval)
+    }
+
+    public var burstThreshold: CFTimeInterval
+    public var holdDuration: CFTimeInterval
+    private var lastCommitAt: CFTimeInterval = 0
+
+    public init(burstThreshold: CFTimeInterval = 0.010,
+                holdDuration: CFTimeInterval = 1.0 / 120.0) {
+        self.burstThreshold = burstThreshold
+        self.holdDuration = holdDuration
+    }
+
+    public mutating func decide(now: CFTimeInterval) -> Decision {
+        guard lastCommitAt > 0 else { return .commit }
+        let until = lastCommitAt + holdDuration
+        if now >= until { return .commit }
+        guard now - lastCommitAt < burstThreshold else { return .commit }
+        return .hold(until: until)
+    }
+    public mutating func noteCommitted(_ now: CFTimeInterval) {
+        lastCommitAt = now
+    }
+
+    public mutating func reset() {
+        lastCommitAt = 0
+    }
+    /// Last `noteCommitted` timestamp, or 0 before the first commit.
+    public var committedAt: CFTimeInterval { lastCommitAt }
+
+    /// Whether a recent frame pair is currently being held before its commit.
+    public func holdActive(now: CFTimeInterval) -> Bool {
+        guard lastCommitAt > 0 else { return false }
+        return now < lastCommitAt + holdDuration && now - lastCommitAt < burstThreshold
+    }
+}
```

### `Sources/FramePlanning/ReadySlotRing.swift`

```diff
diff --git a/Sources/FramePlanning/ReadySlotRing.swift b/Sources/FramePlanning/ReadySlotRing.swift
new file mode 100644
index 0000000..93023d6
--- /dev/null
+++ b/Sources/FramePlanning/ReadySlotRing.swift
@@ -0,0 +1,47 @@
+import Foundation
+
+/// Pure bookkeeping for a fixed-size ring of offscreen textures.
+///
+/// The ring only tracks slot ownership and geometry generations; Metal textures stay in the
+/// renderer. `rebuild()` invalidates every outstanding slot, so a frame that finishes after a
+/// window resize can be returned without corrupting the new ring.
+public struct ReadySlotRing: Equatable, Sendable {
+    public struct Slot: Equatable, Sendable {
+        public let index: Int
+        public let generation: UInt64
+
+        public init(index: Int, generation: UInt64) {
+            self.index = index
+            self.generation = generation
+        }
+    }
+
+    public let capacity: Int
+    public private(set) var generation: UInt64 = 0
+    private var free: [Int]
+
+    public init(capacity: Int = 3) {
+        self.capacity = max(1, capacity)
+        self.free = Array(0..<self.capacity).reversed()
+    }
+
+    public mutating func rebuild() {
+        generation &+= 1
+        free = Array(0..<capacity).reversed()
+    }
+
+    public mutating func borrow() -> Slot? {
+        guard let index = free.popLast() else { return nil }
+        return Slot(index: index, generation: generation)
+    }
+
+    @discardableResult
+    public mutating func giveBack(_ slot: Slot) -> Bool {
+        guard slot.generation == generation, slot.index >= 0, slot.index < capacity else { return false }
+        guard !free.contains(slot.index) else { return false }
+        free.append(slot.index)
+        return true
+    }
+
+    public var available: Int { free.count }
+}
```

### `Sources/FramePlanning/SlotLifecycle.swift`

```diff
diff --git a/Sources/FramePlanning/SlotLifecycle.swift b/Sources/FramePlanning/SlotLifecycle.swift
new file mode 100644
index 0000000..c320de5
--- /dev/null
+++ b/Sources/FramePlanning/SlotLifecycle.swift
@@ -0,0 +1,30 @@
+import Foundation
+
+/// Lifecycle of one ready-texture slot. Used only for freeze forensics: the renderer owns the
+/// actual synchronization, this value records the last transition and how long it has held.
+public struct SlotLifecycle: Equatable, Sendable {
+    public enum Phase: String, Equatable, Sendable {
+        case available
+        case borrowedByPreRender
+        case inFlightPreRenderGPU
+        case readyForPresent
+        case borrowedByPresent
+        case inFlightPresentGPU
+    }
+    public var phase: Phase
+    public var changedAt: Double
+
+    public init(now: Double) {
+        self.phase = .available
+        self.changedAt = now
+    }
+
+    public mutating func transition(to phase: Phase, now: Double) {
+        self.phase = phase
+        self.changedAt = now
+    }
+
+    public func heldMs(now: Double) -> Double {
+        max(0, (now - changedAt) * 1000)
+    }
+}
```

### `Sources/FramePlanning/StagePhaseTiming.swift`

```diff
diff --git a/Sources/FramePlanning/StagePhaseTiming.swift b/Sources/FramePlanning/StagePhaseTiming.swift
new file mode 100644
index 0000000..d8bf11e
--- /dev/null
+++ b/Sources/FramePlanning/StagePhaseTiming.swift
@@ -0,0 +1,55 @@
+import Foundation
+
+/// Decoded-frame phase durations shared by Stage 0 logging and tests. Times are monotonic
+/// seconds; durations are milliseconds. A zero timestamp means the phase was never reached.
+public struct StagePhaseTiming: Equatable, Sendable {
+    public let decodedAt: Double
+    public let preRenderStartedAt: Double
+    public let preRenderCommittedAt: Double
+    public let presentTakenAt: Double
+    public let presentCommittedAt: Double
+    public let presentedAt: Double
+
+    public init(decodedAt: Double,
+                preRenderStartedAt: Double,
+                preRenderCommittedAt: Double,
+                presentTakenAt: Double,
+                presentCommittedAt: Double,
+                presentedAt: Double) {
+        self.decodedAt = decodedAt
+        self.preRenderStartedAt = preRenderStartedAt
+        self.preRenderCommittedAt = preRenderCommittedAt
+        self.presentTakenAt = presentTakenAt
+        self.presentCommittedAt = presentCommittedAt
+        self.presentedAt = presentedAt
+    }
+
+    /// Decode complete → pre-render start. Nonzero values expose upstream backpressure.
+    public var decToPre: Double {
+        max(0, (preRenderStartedAt - decodedAt) * 1000)
+    }
+
+    /// Pre-render commit → present path takes the ready frame. In VSync this is the display-link
+    /// wait; in low-latency mode it includes pacer hold and drawable acquisition.
+    public var readyWait: Double? {
+        guard preRenderCommittedAt > 0, presentTakenAt > 0 else { return nil }
+        return max(0, (presentTakenAt - preRenderCommittedAt) * 1000)
+    }
+    /// Pre-render start → commit; includes any wait inside borrow() or command encoding.
+    public var preRenderEncode: Double? {
+        guard preRenderStartedAt > 0, preRenderCommittedAt > 0 else { return nil }
+        return max(0, (preRenderCommittedAt - preRenderStartedAt) * 1000)
+    }
+
+    /// Present takes the ready frame → present commit; includes nextDrawable and command encoding.
+    public var presentEncode: Double? {
+        guard presentTakenAt > 0, presentCommittedAt > 0 else { return nil }
+        return max(0, (presentCommittedAt - presentTakenAt) * 1000)
+    }
+
+    /// Present command buffer commit → presentedTime; comparable with the old 21–24 ms baseline.
+    public var presentCommitToPresented: Double? {
+        guard presentCommittedAt > 0, presentedAt > 0 else { return nil }
+        return max(0, (presentedAt - presentCommittedAt) * 1000)
+    }
+}
```

### `Sources/FramePlanning/StallWatchdog.swift`

```diff
diff --git a/Sources/FramePlanning/StallWatchdog.swift b/Sources/FramePlanning/StallWatchdog.swift
new file mode 100644
index 0000000..d247f5e
--- /dev/null
+++ b/Sources/FramePlanning/StallWatchdog.swift
@@ -0,0 +1,16 @@
+import Foundation
+
+/// Detects a presenter that stopped making progress and needs a wake nudge. It only observes
+/// timestamps; recovery and logging stay in the renderer.
+public struct StallWatchdog: Equatable, Sendable {
+    public let threshold: Double
+
+    public init(threshold: Double = 0.25) {
+        self.threshold = threshold
+    }
+
+    public func shouldForceWake(now: Double, lastProgressAt: Double) -> Bool {
+        guard lastProgressAt > 0 else { return false }
+        return now - lastProgressAt >= threshold
+    }
+}
```

### `Sources/FramePlanning/DecoderRecoveryPolicy.swift`

```diff
diff --git a/Sources/FramePlanning/DecoderRecoveryPolicy.swift b/Sources/FramePlanning/DecoderRecoveryPolicy.swift
new file mode 100644
index 0000000..42042e6
--- /dev/null
+++ b/Sources/FramePlanning/DecoderRecoveryPolicy.swift
@@ -0,0 +1,42 @@
+import Foundation
+
+/// Decides when repeated decode failures justify rebuilding the VideoToolbox session.
+/// The counter resets on a successful frame; rebuilds are rate-limited to avoid thrashing.
+public struct DecoderRecoveryPolicy: Equatable, Sendable {
+    public let failureThreshold: Int
+    public let rebuildCooldown: CFTimeInterval
+    public private(set) var consecutiveFailures = 0
+    public private(set) var lastRebuildAt: CFTimeInterval = 0
+
+    public init(failureThreshold: Int = 30, rebuildCooldown: CFTimeInterval = 2) {
+        self.failureThreshold = max(1, failureThreshold)
+        self.rebuildCooldown = max(0, rebuildCooldown)
+    }
+
+    /// Returns true when the caller should invalidate and rebuild the decoder session.
+    public mutating func recordFailure(now: CFTimeInterval) -> Bool {
+        consecutiveFailures += 1
+        guard consecutiveFailures >= failureThreshold else { return false }
+        guard now - lastRebuildAt >= rebuildCooldown else { return false }
+        consecutiveFailures = 0
+        lastRebuildAt = now
+        return true
+    }
+
+    public mutating func recordSuccess() {
+        consecutiveFailures = 0
+    }
+    public private(set) var awaitingKeyframe = false
+
+    public mutating func beginAwaitingKeyframe() {
+        awaitingKeyframe = true
+    }
+
+    public mutating func noteIRAP() {
+        awaitingKeyframe = false
+    }
+
+    public func allowsFeed(hasIRAP: Bool) -> Bool {
+        !awaitingKeyframe || hasIRAP
+    }
+}
```

### `Sources/PS5Stream/ReadyTexturePool.swift`

```diff
diff --git a/Sources/PS5Stream/ReadyTexturePool.swift b/Sources/PS5Stream/ReadyTexturePool.swift
new file mode 100644
index 0000000..42d192c
--- /dev/null
+++ b/Sources/PS5Stream/ReadyTexturePool.swift
@@ -0,0 +1,109 @@
+import FramePlanning
+import QuartzCore
+import Metal
+
+/// A fixed-size ring of output-sized textures. Pre-rendering borrows a slot, renders into it, and
+/// hands it to the presenter; the presenter returns it after the blit completes.
+final class ReadyTexturePool {
+    struct Slot {
+        let ring: ReadySlotRing.Slot
+        let texture: MTLTexture
+    }
+
+    private let device: MTLDevice
+    private let lock = NSLock()
+    private var ring: ReadySlotRing
+    private var textures: [MTLTexture] = []
+    private var width = 0
+    private var height = 0
+    private var format: MTLPixelFormat = .rgba16Float
+    private var lifecycle: [SlotLifecycle] = []
+
+    init(device: MTLDevice, capacity: Int = 3) {
+        self.device = device
+        self.ring = ReadySlotRing(capacity: capacity)
+        self.lifecycle = (0..<capacity).map { _ in SlotLifecycle(now: CACurrentMediaTime()) }
+    }
+
+    /// Rebuilds the textures when the drawable geometry or format changes. Outstanding slots from
+    /// the previous generation become invalid; frames still holding them can be returned safely.
+    @discardableResult
+    func ensure(width: Int, height: Int, format: MTLPixelFormat) -> Bool {
+        lock.lock()
+        defer { lock.unlock() }
+        guard width > 0, height > 0 else { return false }
+        if width == self.width, height == self.height, format == self.format, !textures.isEmpty {
+            return true
+        }
+        let desc = MTLTextureDescriptor.texture2DDescriptor(
+            pixelFormat: format, width: width, height: height, mipmapped: false)
+        desc.usage = [.renderTarget, .shaderRead]
+        desc.storageMode = .private
+        var fresh: [MTLTexture] = []
+        fresh.reserveCapacity(ring.capacity)
+        for _ in 0..<ring.capacity {
+            guard let texture = device.makeTexture(descriptor: desc) else { return false }
+            fresh.append(texture)
+        }
+        textures = fresh
+        self.width = width
+        self.height = height
+        self.format = format
+        ring.rebuild()
+        lifecycle = (0..<ring.capacity).map { _ in SlotLifecycle(now: CACurrentMediaTime()) }
+        return true
+    }
+
+    func borrow() -> Slot? {
+        lock.lock()
+        defer { lock.unlock() }
+        guard let slot = ring.borrow(), textures.indices.contains(slot.index) else { return nil }
+        lifecycle[slot.index].transition(to: .borrowedByPreRender, now: CACurrentMediaTime())
+        return Slot(ring: slot, texture: textures[slot.index])
+    }
+
+    func giveBack(_ slot: Slot) {
+        lock.lock()
+        defer { lock.unlock() }
+        guard ring.giveBack(slot.ring), lifecycle.indices.contains(slot.ring.index) else { return }
+        lifecycle[slot.ring.index].transition(to: .available, now: CACurrentMediaTime())
+    }
+    func markInFlightPreRender(_ slot: Slot) {
+        transition(slot, to: .inFlightPreRenderGPU)
+    }
+    func markReadyForPresent(_ slot: Slot) {
+        transition(slot, to: .readyForPresent)
+    }
+    func markBorrowedByPresent(_ slot: Slot) {
+        transition(slot, to: .borrowedByPresent)
+    }
+    func markInFlightPresent(_ slot: Slot) {
+        transition(slot, to: .inFlightPresentGPU)
+    }
+    func diagnostics() -> String {
+        lock.lock()
+        defer { lock.unlock() }
+        let now = CACurrentMediaTime()
+        return lifecycle.map { "\($0.phase.rawValue):\($0.heldMs(now: now))" }.joined(separator: ",")
+    }
+
+    private func transition(_ slot: Slot, to phase: SlotLifecycle.Phase) {
+        lock.lock()
+        guard slot.ring.generation == ring.generation,
+              lifecycle.indices.contains(slot.ring.index) else { lock.unlock(); return }
+        lifecycle[slot.ring.index].transition(to: phase, now: CACurrentMediaTime())
+        lock.unlock()
+    }
+
+    var available: Int {
+        lock.lock()
+        defer { lock.unlock() }
+        return ring.available
+    }
+
+    var size: (width: Int, height: Int) {
+        lock.lock()
+        defer { lock.unlock() }
+        return (width, height)
+    }
+}
```

### `Sources/PS5Stream/Stage0Trace.swift`

```diff
diff --git a/Sources/PS5Stream/Stage0Trace.swift b/Sources/PS5Stream/Stage0Trace.swift
new file mode 100644
index 0000000..d467acd
--- /dev/null
+++ b/Sources/PS5Stream/Stage0Trace.swift
@@ -0,0 +1,346 @@
+import Foundation
+import FramePlanning
+import QuartzCore
+
+/// One decoded frame's path through the client. The fields are written from the decoder,
+/// render queue and presented handler, so each transition is protected by a lock.
+final class FrameTrace {
+    struct Snapshot {
+        let receivedAt: CFTimeInterval
+        let decodedAt: CFTimeInterval
+        let enqueuedAt: CFTimeInterval
+        let tickAt: CFTimeInterval
+        let targetAt: CFTimeInterval
+        let drawableRequestedAt: CFTimeInterval
+        let drawableAt: CFTimeInterval
+        let renderStartedAt: CFTimeInterval
+        let committedAt: CFTimeInterval
+        let gpuStart: CFTimeInterval
+        let gpuEnd: CFTimeInterval
+        let presentTakenAt: CFTimeInterval
+        let presentCommittedAt: CFTimeInterval
+        let presentedAt: CFTimeInterval
+        let presentValid: Bool
+    }
+
+    let receivedAt: CFTimeInterval
+    let decodedAt: CFTimeInterval
+    private let lock = NSLock()
+    private var presentValid = true
+    private var enqueuedAt: CFTimeInterval = 0
+    private var tickAt: CFTimeInterval = 0
+    private var targetAt: CFTimeInterval = 0
+    private var drawableRequestedAt: CFTimeInterval = 0
+    private var drawableAt: CFTimeInterval = 0
+    private var renderStartedAt: CFTimeInterval = 0
+    private var committedAt: CFTimeInterval = 0
+    private var presentTakenAt: CFTimeInterval = 0
+    private var presentCommittedAt: CFTimeInterval = 0
+    private var gpuStart: CFTimeInterval = 0
+    private var gpuEnd: CFTimeInterval = 0
+    private var presentedAt: CFTimeInterval = 0
+    private var finished = false
+
+    init(receivedAt: CFTimeInterval, decodedAt: CFTimeInterval) {
+        self.receivedAt = receivedAt
+        self.decodedAt = decodedAt
+    }
+
+    func markEnqueued(_ at: CFTimeInterval) {
+        lock.lock(); enqueuedAt = at; lock.unlock()
+    }
+    func markTick(_ at: CFTimeInterval) {
+        lock.lock(); tickAt = at; lock.unlock()
+    }
+
+    func markTarget(_ at: CFTimeInterval) {
+        lock.lock(); targetAt = at; lock.unlock()
+    }
+
+    func markDrawableRequested(_ at: CFTimeInterval) {
+        lock.lock(); drawableRequestedAt = at; lock.unlock()
+    }
+
+    func markDrawableAcquired(_ at: CFTimeInterval) {
+        lock.lock(); drawableAt = at; lock.unlock()
+    }
+
+    func markRenderStarted(_ at: CFTimeInterval) {
+        lock.lock(); renderStartedAt = at; lock.unlock()
+    }
+
+    func markCommitted(_ at: CFTimeInterval) {
+        lock.lock(); committedAt = at; lock.unlock()
+    }
+    func markPresentTaken(_ at: CFTimeInterval) {
+        lock.lock(); presentTakenAt = at; lock.unlock()
+    }
+    func markPresentCommitted(_ at: CFTimeInterval) {
+        lock.lock(); presentCommittedAt = at; lock.unlock()
+    }
+
+    func markGPU(start: CFTimeInterval, end: CFTimeInterval) {
+        lock.lock()
+        gpuStart = start
+        gpuEnd = end
+        lock.unlock()
+        finishIfReady()
+    }
+
+    func markPresented(_ at: CFTimeInterval, valid: Bool = true) {
+        lock.lock()
+        presentedAt = at
+        presentValid = valid
+        lock.unlock()
+        finishIfReady()
+    }
+
+    private func finishIfReady() {
+        lock.lock()
+        guard !finished, gpuEnd > 0, presentedAt > 0 else {
+            lock.unlock()
+            return
+        }
+        finished = true
+        let snapshot = Snapshot(
+            receivedAt: receivedAt,
+            decodedAt: decodedAt,
+            enqueuedAt: enqueuedAt,
+            tickAt: tickAt,
+            targetAt: targetAt,
+            drawableRequestedAt: drawableRequestedAt,
+            drawableAt: drawableAt,
+            renderStartedAt: renderStartedAt,
+            committedAt: committedAt,
+            gpuStart: gpuStart,
+            gpuEnd: gpuEnd,
+            presentTakenAt: presentTakenAt,
+            presentCommittedAt: presentCommittedAt,
+            presentedAt: presentedAt,
+            presentValid: presentValid)
+        lock.unlock()
+        Stage0Trace.shared.record(snapshot)
+    }
+}
+
+/// Stage 0 diagnostics. This only observes timestamps: it never changes frame selection,
+/// pacing or rendering. A stall snapshot is written to /tmp when a gap crosses the threshold.
+final class Stage0Trace {
+    static let shared = Stage0Trace()
+
+    private let lock = NSLock()
+    private var events: [String] = []
+    private var inputSendSamples: [Double] = []
+    private var receiveToDecodeSamples: [Double] = []
+    private var receiveGapSamples: [Double] = []
+    private var callbackLagSamples: [Double] = []
+    private var queueWaitSamples: [Double] = []
+    private var drawableWaitSamples: [Double] = []
+    private var wakeSamples: [Double] = []
+    private var dispatchSamples: [Double] = []
+    private var encodeSamples: [Double] = []
+    private var gpuSamples: [Double] = []
+    private var gpuToPresentSamples: [Double] = []
+    private var commitToPresentSamples: [Double] = []
+    private var readyWaitSamples: [Double] = []
+    private var presentCommitToPresentSamples: [Double] = []
+    private var preEncodeSamples: [Double] = []
+    private var presentEncodeSamples: [Double] = []
+    private var presentLeadSamples: [Double] = []
+    private var totalSamples: [Double] = []
+    private var lastReceivedAt: CFTimeInterval = 0
+    private var lastDisplayLinkAt: CFTimeInterval = 0
+    private var lastDumpAt: CFTimeInterval = 0
+    private var presentFallbackCount = 0
+    private var lastFallbackReported = 0
+
+    private static let capacity = 240
+    private let dumpQueue = DispatchQueue(label: "ps5stream.stage0.dump", qos: .utility)
+
+    private init() {}
+
+    func event(_ text: String) {
+        lock.lock()
+        events.append(String(format: "%.3f %@", CACurrentMediaTime(), text))
+        if events.count > Self.capacity { events.removeFirst() }
+        lock.unlock()
+    }
+    func presentFallback() {
+        lock.lock(); presentFallbackCount += 1; lock.unlock()
+    }
+
+    func inputSend(_ ms: Double) {
+        lock.lock()
+        inputSendSamples.append(ms)
+        if inputSendSamples.count > Self.capacity { inputSendSamples.removeFirst() }
+        lock.unlock()
+    }
+
+    /// Network arrival gap, measured where the chiaki callback hands the access unit over.
+    func received(_ at: CFTimeInterval) {
+        guard at > 0 else { return }
+        lock.lock()
+        if lastReceivedAt > 0 {
+            let gap = (at - lastReceivedAt) * 1000
+            receiveGapSamples.append(gap)
+            if receiveGapSamples.count > Self.capacity { receiveGapSamples.removeFirst() }
+        }
+        lastReceivedAt = at
+        lock.unlock()
+    }
+
+    /// Display-link callback gap and lateness. `timestamp` is the vsync this callback belongs
+    /// to; `at - timestamp` is how late the main run loop delivered it.
+    func displayLinkTick(_ at: CFTimeInterval, timestamp: CFTimeInterval) {
+        lock.lock()
+        if timestamp > 0 {
+            callbackLagSamples.append(max(0, (at - timestamp) * 1000))
+            trim(&callbackLagSamples)
+        }
+        if lastDisplayLinkAt > 0 {
+            let gap = (at - lastDisplayLinkAt) * 1000
+            if gap > 16.7 {
+                events.append(String(format: "%.3f display link gap %.1f ms", at, gap))
+                if events.count > Self.capacity { events.removeFirst() }
+            }
+        }
+        lastDisplayLinkAt = at
+        lock.unlock()
+    }
+
+    func record(_ s: FrameTrace.Snapshot) {
+        let timing = StagePhaseTiming(decodedAt: s.decodedAt,
+                                      preRenderStartedAt: s.renderStartedAt,
+                                      preRenderCommittedAt: s.committedAt,
+                                      presentTakenAt: s.presentTakenAt,
+                                      presentCommittedAt: s.presentCommittedAt,
+                                      presentedAt: s.presentedAt)
+        let receiveToDecode = max(0, (s.decodedAt - s.receivedAt) * 1000)
+        let queueWait = timing.decToPre
+        let drawableWait = s.drawableAt > 0 && s.drawableRequestedAt > 0
+            ? max(0, (s.drawableAt - s.drawableRequestedAt) * 1000) : 0
+        let wake = s.tickAt > 0 && s.drawableRequestedAt > 0
+            ? max(0, (s.drawableRequestedAt - s.tickAt) * 1000) : 0
+        let dispatch = s.tickAt > 0 && s.renderStartedAt > 0
+            ? max(0, (s.renderStartedAt - s.tickAt) * 1000) : 0
+        let encode = max(0, (s.committedAt - s.renderStartedAt) * 1000)
+        let preEncode = timing.preRenderEncode ?? encode
+        let presentEncode = timing.presentEncode ?? 0
+        let gpu = max(0, (s.gpuEnd - s.gpuStart) * 1000)
+        let gpuToPresent = max(0, (s.presentedAt - s.gpuEnd) * 1000)
+        let commitToPresent = max(0, (s.presentedAt - s.committedAt) * 1000)
+        // Signed: a negative value means the display link target was already in the past.
+        let presentLead = s.targetAt > 0 ? (s.presentedAt - s.targetAt) * 1000 : 0
+        let total = max(0, (s.presentedAt - s.decodedAt) * 1000)
+        lock.lock()
+        receiveToDecodeSamples.append(receiveToDecode)
+        queueWaitSamples.append(queueWait)
+        if let readyWait = timing.readyWait { readyWaitSamples.append(readyWait) }
+        drawableWaitSamples.append(drawableWait)
+        wakeSamples.append(wake)
+        dispatchSamples.append(dispatch)
+        encodeSamples.append(encode)
+        if let value = timing.preRenderEncode { preEncodeSamples.append(value) }
+        if let value = timing.presentEncode { presentEncodeSamples.append(value) }
+        gpuSamples.append(gpu)
+        if s.presentValid {
+            gpuToPresentSamples.append(gpuToPresent)
+            commitToPresentSamples.append(commitToPresent)
+            if let presentCommit = timing.presentCommitToPresented {
+                presentCommitToPresentSamples.append(presentCommit)
+            }
+            presentLeadSamples.append(presentLead)
+            totalSamples.append(total)
+        }
+        trim(&receiveToDecodeSamples)
+        trim(&queueWaitSamples)
+        trim(&drawableWaitSamples)
+        trim(&wakeSamples)
+        trim(&readyWaitSamples)
+        trim(&dispatchSamples)
+        trim(&encodeSamples)
+        trim(&preEncodeSamples)
+        trim(&presentEncodeSamples)
+        trim(&gpuSamples)
+        if s.presentValid {
+            trim(&gpuToPresentSamples)
+            trim(&commitToPresentSamples)
+            trim(&presentLeadSamples)
+            trim(&presentCommitToPresentSamples)
+            trim(&totalSamples)
+        }
+        lock.unlock()
+    }
+
+    private func trim(_ values: inout [Double]) {
+        if values.count > Self.capacity { values.removeFirst() }
+    }
+
+    /// Called only on a real scheduling/network gap. The ring is copied before the file write,
+    /// so the render queue is never blocked by disk I/O.
+    func dumpIfStalled(_ reason: String) {
+        let now = CACurrentMediaTime()
+        lock.lock()
+        guard now - lastDumpAt > 5 else {
+            lock.unlock()
+            return
+        }
+        lastDumpAt = now
+        let copy = events
+        lock.unlock()
+
+        dumpQueue.async {
+            let path = "/tmp/ps5stream-stall-\(Int(Date().timeIntervalSince1970)).log"
+            let header = "Stage 0 stall: \(reason)\n"
+            let body = copy.joined(separator: "\n") + "\n"
+            try? (header + body).write(toFile: path, atomically: true, encoding: .utf8)
+            print("stage0: dumped stall trace \(path)")
+        }
+    }
+
+    /// Valid decode → presented percentiles for the HUD primary latency number.
+    func latencyPair() -> (p50: Double, p95: Double) {
+        lock.lock()
+        let values = totalSamples
+        lock.unlock()
+        guard !values.isEmpty else { return (0, 0) }
+        let sorted = values.sorted()
+        return (sorted[sorted.count / 2],
+                sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))])
+    }
+    func summary() -> String {
+        lock.lock()
+        let receive = percentilePair(receiveToDecodeSamples)
+        let receiveGap = percentilePair(receiveGapSamples)
+        let input = percentilePair(inputSendSamples)
+        let queue = percentilePair(queueWaitSamples)
+        let readyWait = percentilePair(readyWaitSamples)
+        let drawable = percentilePair(drawableWaitSamples)
+        let wake = percentilePair(wakeSamples)
+        let dispatch = percentilePair(dispatchSamples)
+        let callbackLag = percentilePair(callbackLagSamples)
+        let encode = percentilePair(encodeSamples)
+        let preEncode = percentilePair(preEncodeSamples)
+        let presentEncode = percentilePair(presentEncodeSamples)
+        let gpu = percentilePair(gpuSamples)
+        let gpuPresent = percentilePair(gpuToPresentSamples)
+        let commitPresent = percentilePair(commitToPresentSamples)
+        let presentCommit = percentilePair(presentCommitToPresentSamples)
+        let lead = percentilePair(presentLeadSamples)
+        let total = percentilePair(totalSamples)
+        let fallbackDelta = presentFallbackCount - lastFallbackReported
+        lastFallbackReported = presentFallbackCount
+        lock.unlock()
+        return "stage0 recv \(receive) in-gap \(receiveGap) send \(input) dec→pre \(queue) ready_wait \(readyWait) "
+            + "cb-lag \(callbackLag) wake \(wake) disp \(dispatch) draw \(drawable) pre_enc \(preEncode) pres_enc \(presentEncode) "
+            + "gpu \(gpu) gpu→pres \(gpuPresent) c→pres \(commitPresent) pres_c→pres \(presentCommit) lead \(lead) total \(total) zero \(fallbackDelta) ms"
+    }
+
+    private func percentilePair(_ values: [Double]) -> String {
+        guard !values.isEmpty else { return "—" }
+        let sorted = values.sorted()
+        let p50 = sorted[sorted.count / 2]
+        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
+        return String(format: "%.1f/%.1f", p50, p95)
+    }
+}
```

### `Tests/FramePlanningTests/DecoderRecoveryPolicyTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/DecoderRecoveryPolicyTests.swift b/Tests/FramePlanningTests/DecoderRecoveryPolicyTests.swift
new file mode 100644
index 0000000..146c7a2
--- /dev/null
+++ b/Tests/FramePlanningTests/DecoderRecoveryPolicyTests.swift
@@ -0,0 +1,47 @@
+import XCTest
+@testable import FramePlanning
+
+final class DecoderRecoveryPolicyTests: XCTestCase {
+    func testDoesNotRebuildBeforeThreshold() {
+        var policy = DecoderRecoveryPolicy(failureThreshold: 3, rebuildCooldown: 2)
+        XCTAssertFalse(policy.recordFailure(now: 100))
+        XCTAssertFalse(policy.recordFailure(now: 100.1))
+    }
+
+    func testRebuildsAtThreshold() {
+        var policy = DecoderRecoveryPolicy(failureThreshold: 3, rebuildCooldown: 2)
+        _ = policy.recordFailure(now: 100)
+        _ = policy.recordFailure(now: 100.1)
+        XCTAssertTrue(policy.recordFailure(now: 100.2))
+    }
+
+    func testSuccessResetsFailures() {
+        var policy = DecoderRecoveryPolicy(failureThreshold: 3, rebuildCooldown: 2)
+        _ = policy.recordFailure(now: 100)
+        _ = policy.recordFailure(now: 100.1)
+        policy.recordSuccess()
+        XCTAssertFalse(policy.recordFailure(now: 100.2))
+        XCTAssertFalse(policy.recordFailure(now: 100.3))
+    }
+
+    func testCooldownSuppressesRepeatedRebuilds() {
+        var policy = DecoderRecoveryPolicy(failureThreshold: 2, rebuildCooldown: 2)
+        _ = policy.recordFailure(now: 100)
+        XCTAssertTrue(policy.recordFailure(now: 100.1))
+        _ = policy.recordFailure(now: 100.2)
+        XCTAssertFalse(policy.recordFailure(now: 100.3))
+    }
+    func testAwaitingKeyframeSkipsPictures() {
+        var policy = DecoderRecoveryPolicy()
+        policy.beginAwaitingKeyframe()
+        XCTAssertFalse(policy.allowsFeed(hasIRAP: false))
+        XCTAssertTrue(policy.allowsFeed(hasIRAP: true))
+    }
+
+    func testIRAPClearsGate() {
+        var policy = DecoderRecoveryPolicy()
+        policy.beginAwaitingKeyframe()
+        policy.noteIRAP()
+        XCTAssertTrue(policy.allowsFeed(hasIRAP: false))
+    }
+}
```

### `Tests/FramePlanningTests/LowLatencyPacerStateTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/LowLatencyPacerStateTests.swift b/Tests/FramePlanningTests/LowLatencyPacerStateTests.swift
new file mode 100644
index 0000000..840bc0d
--- /dev/null
+++ b/Tests/FramePlanningTests/LowLatencyPacerStateTests.swift
@@ -0,0 +1,24 @@
+import XCTest
+@testable import FramePlanning
+
+final class LowLatencyPacerStateTests: XCTestCase {
+    func testHoldActiveAfterRecentCommit() {
+        var pacer = LowLatencyPacer()
+        pacer.noteCommitted(100)
+        XCTAssertTrue(pacer.holdActive(now: 100.005))
+    }
+
+    func testHoldInactiveBeforeFirstCommitAndAfterReset() {
+        var pacer = LowLatencyPacer()
+        XCTAssertFalse(pacer.holdActive(now: 100))
+        pacer.noteCommitted(100)
+        pacer.reset()
+        XCTAssertFalse(pacer.holdActive(now: 100.005))
+    }
+
+    func testCommittedAtExposesLastCommit() {
+        var pacer = LowLatencyPacer()
+        pacer.noteCommitted(100.5)
+        XCTAssertEqual(pacer.committedAt, 100.5, accuracy: 0.001)
+    }
+}
```

### `Tests/FramePlanningTests/LowLatencyPacerTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/LowLatencyPacerTests.swift b/Tests/FramePlanningTests/LowLatencyPacerTests.swift
new file mode 100644
index 0000000..ab75df6
--- /dev/null
+++ b/Tests/FramePlanningTests/LowLatencyPacerTests.swift
@@ -0,0 +1,39 @@
+import Testing
+import FramePlanning
+
+struct LowLatencyPacerTests {
+    @Test func firstFrameCommits() {
+        var pacer = LowLatencyPacer()
+        #expect(pacer.decide(now: 100) == .commit)
+    }
+
+    @Test func normalSixtyHertzSpacingCommits() {
+        var pacer = LowLatencyPacer()
+        pacer.noteCommitted(100)
+        #expect(pacer.decide(now: 100.0167) == .commit)
+    }
+
+    @Test func burstPairHoldsOneBeat() {
+        var pacer = LowLatencyPacer()
+        pacer.noteCommitted(100)
+        let decision = pacer.decide(now: 100.001)
+        #expect(decision == .hold(until: 100 + 1.0 / 120.0))
+    }
+
+    @Test func holdExpiresThenCommits() {
+        var pacer = LowLatencyPacer()
+        pacer.noteCommitted(100)
+        guard case .hold(let until) = pacer.decide(now: 100.001) else {
+            Issue.record("expected hold")
+            return
+        }
+        #expect(pacer.decide(now: until) == .commit)
+    }
+
+    @Test func resetForgetsTheLastCommit() {
+        var pacer = LowLatencyPacer()
+        pacer.noteCommitted(100)
+        pacer.reset()
+        #expect(pacer.decide(now: 100.001) == .commit)
+    }
+}
```

### `Tests/FramePlanningTests/ReadySlotRingTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/ReadySlotRingTests.swift b/Tests/FramePlanningTests/ReadySlotRingTests.swift
new file mode 100644
index 0000000..88f4c34
--- /dev/null
+++ b/Tests/FramePlanningTests/ReadySlotRingTests.swift
@@ -0,0 +1,38 @@
+import Testing
+import FramePlanning
+
+struct ReadySlotRingTests {
+    @Test func borrowsUntilCapacityThenRecycles() {
+        var ring = ReadySlotRing(capacity: 3)
+        #expect(ring.available == 3)
+        let a = ring.borrow()
+        let b = ring.borrow()
+        let c = ring.borrow()
+        #expect(a != nil && b != nil && c != nil)
+        #expect(ring.borrow() == nil, "fourth borrow must fail")
+        #expect(ring.available == 0)
+
+        ring.giveBack(a!)
+        #expect(ring.available == 1)
+        #expect(ring.borrow() != nil)
+    }
+
+    @Test func rebuildInvalidatesOutstandingSlots() {
+        var ring = ReadySlotRing(capacity: 2)
+        let old = ring.borrow()!
+        ring.rebuild()
+        ring.giveBack(old)
+        #expect(ring.available == 2, "stale generation must not return a slot to the new ring")
+        let fresh = ring.borrow()!
+        #expect(fresh.generation != old.generation)
+        #expect(fresh.index >= 0 && fresh.index < 2)
+    }
+
+    @Test func doubleReturnIsIgnored() {
+        var ring = ReadySlotRing(capacity: 2)
+        let slot = ring.borrow()!
+        ring.giveBack(slot)
+        ring.giveBack(slot)
+        #expect(ring.available == 2)
+    }
+}
```

### `Tests/FramePlanningTests/ReadySlotRingGenerationTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/ReadySlotRingGenerationTests.swift b/Tests/FramePlanningTests/ReadySlotRingGenerationTests.swift
new file mode 100644
index 0000000..e9a6fd2
--- /dev/null
+++ b/Tests/FramePlanningTests/ReadySlotRingGenerationTests.swift
@@ -0,0 +1,19 @@
+import XCTest
+@testable import FramePlanning
+
+final class ReadySlotRingGenerationTests: XCTestCase {
+    func testStaleGenerationCannotFreeANewSlot() {
+        var ring = ReadySlotRing(capacity: 1)
+        let old = try! XCTUnwrap(ring.borrow())
+        ring.rebuild()
+        XCTAssertFalse(ring.giveBack(old))
+        XCTAssertEqual(ring.available, 1)
+    }
+
+    func testDuplicateGiveBackIsRejected() {
+        var ring = ReadySlotRing(capacity: 1)
+        let slot = try! XCTUnwrap(ring.borrow())
+        XCTAssertTrue(ring.giveBack(slot))
+        XCTAssertFalse(ring.giveBack(slot))
+    }
+}
```

### `Tests/FramePlanningTests/SlotLifecycleTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/SlotLifecycleTests.swift b/Tests/FramePlanningTests/SlotLifecycleTests.swift
new file mode 100644
index 0000000..6e2f12f
--- /dev/null
+++ b/Tests/FramePlanningTests/SlotLifecycleTests.swift
@@ -0,0 +1,25 @@
+import XCTest
+@testable import FramePlanning
+
+final class SlotLifecycleTests: XCTestCase {
+    func testNewSlotStartsAvailable() {
+        let slot = SlotLifecycle(now: 100)
+        XCTAssertEqual(slot.phase, .available)
+        XCTAssertEqual(slot.heldMs(now: 100), 0, accuracy: 0.001)
+    }
+
+    func testTransitionUpdatesPhaseAndHeldTime() {
+        var slot = SlotLifecycle(now: 100)
+        slot.transition(to: .borrowedByPresent, now: 100.005)
+        XCTAssertEqual(slot.phase, .borrowedByPresent)
+        XCTAssertEqual(slot.heldMs(now: 100.025), 20, accuracy: 0.001)
+    }
+
+    func testGiveBackResetsToAvailable() {
+        var slot = SlotLifecycle(now: 100)
+        slot.transition(to: .inFlightPresentGPU, now: 100.010)
+        slot.transition(to: .available, now: 100.020)
+        XCTAssertEqual(slot.phase, .available)
+        XCTAssertEqual(slot.heldMs(now: 100.025), 5, accuracy: 0.001)
+    }
+}
```

### `Tests/FramePlanningTests/StagePhaseTimingTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/StagePhaseTimingTests.swift b/Tests/FramePlanningTests/StagePhaseTimingTests.swift
new file mode 100644
index 0000000..0c69cd4
--- /dev/null
+++ b/Tests/FramePlanningTests/StagePhaseTimingTests.swift
@@ -0,0 +1,63 @@
+import XCTest
+@testable import FramePlanning
+
+final class StagePhaseTimingTests: XCTestCase {
+    func testDecodeToPreRenderStart() {
+        let t = StagePhaseTiming(decodedAt: 100,
+                                 preRenderStartedAt: 100.003,
+                                 preRenderCommittedAt: 0,
+                                 presentTakenAt: 0,
+                                 presentCommittedAt: 0,
+                                 presentedAt: 0)
+        XCTAssertEqual(t.decToPre, 3.0, accuracy: 0.001)
+    }
+
+    func testReadyWaitExposesPreRenderCommitToPresentTake() {
+        let t = StagePhaseTiming(decodedAt: 100,
+                                 preRenderStartedAt: 100.002,
+                                 preRenderCommittedAt: 100.010,
+                                 presentTakenAt: 100.0267,
+                                 presentCommittedAt: 0,
+                                 presentedAt: 0)
+        XCTAssertEqual(t.readyWait ?? -1, 16.7, accuracy: 0.01)
+    }
+
+    func testPresentCommitToPresented() {
+        let t = StagePhaseTiming(decodedAt: 100,
+                                 preRenderStartedAt: 100.002,
+                                 preRenderCommittedAt: 100.010,
+                                 presentTakenAt: 100.011,
+                                 presentCommittedAt: 100.030,
+                                 presentedAt: 100.054)
+        XCTAssertEqual(t.presentCommitToPresented ?? -1, 24.0, accuracy: 0.001)
+    }
+
+    func testReadyWaitIsNilWithoutPresentTake() {
+        let t = StagePhaseTiming(decodedAt: 100,
+                                 preRenderStartedAt: 100.002,
+                                 preRenderCommittedAt: 100.010,
+                                 presentTakenAt: 0,
+                                 presentCommittedAt: 100.030,
+                                 presentedAt: 100.054)
+        XCTAssertNil(t.readyWait)
+    }
+    func testPreRenderEncodeIsStartToCommit() {
+        let t = StagePhaseTiming(decodedAt: 100,
+                                 preRenderStartedAt: 100.002,
+                                 preRenderCommittedAt: 100.0125,
+                                 presentTakenAt: 100.02,
+                                 presentCommittedAt: 100.0305,
+                                 presentedAt: 100.054)
+        XCTAssertEqual(t.preRenderEncode ?? -1, 10.5, accuracy: 0.001)
+    }
+
+    func testPresentEncodeIsTakeToCommit() {
+        let t = StagePhaseTiming(decodedAt: 100,
+                                 preRenderStartedAt: 100.002,
+                                 preRenderCommittedAt: 100.0125,
+                                 presentTakenAt: 100.0200,
+                                 presentCommittedAt: 100.0305,
+                                 presentedAt: 100.054)
+        XCTAssertEqual(t.presentEncode ?? -1, 10.5, accuracy: 0.001)
+    }
+}
```

### `Tests/FramePlanningTests/StallWatchdogTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/StallWatchdogTests.swift b/Tests/FramePlanningTests/StallWatchdogTests.swift
new file mode 100644
index 0000000..a57face
--- /dev/null
+++ b/Tests/FramePlanningTests/StallWatchdogTests.swift
@@ -0,0 +1,19 @@
+import XCTest
+@testable import FramePlanning
+
+final class StallWatchdogTests: XCTestCase {
+    func testDoesNotWakeBeforeThreshold() {
+        let watchdog = StallWatchdog(threshold: 0.25)
+        XCTAssertFalse(watchdog.shouldForceWake(now: 100.20, lastProgressAt: 100.00))
+    }
+
+    func testWakesWhenProgressStopsForThreshold() {
+        let watchdog = StallWatchdog(threshold: 0.25)
+        XCTAssertTrue(watchdog.shouldForceWake(now: 100.25, lastProgressAt: 100.00))
+    }
+
+    func testDoesNotWakeWithoutAProgressBaseline() {
+        let watchdog = StallWatchdog(threshold: 0.25)
+        XCTAssertFalse(watchdog.shouldForceWake(now: 100.25, lastProgressAt: 0))
+    }
+}
```

## 6. 给专家的三个问题

1. generation 校验现在同时覆盖 `ReadySlotRing.giveBack` 的返回值与 `ReadyTexturePool.transition` 的 generation guard，是否还有 resize 期间的旧槽污染路径？
2. `readyPool` 改为 `let`，两种模式统一 `readyDepth == 0`，容量仍为 2；这样保留一个 present 备用槽但不再囤第二帧，是否符合预期？
3. 解码器现在在重建后跳过非 IRAP 帧，并在 IRAP 到达时重建/清门控；是否还需要在 skip 期间暂停 `requestKeyframe` 的 0.3 s 冷却，避免 IDR 请求过密？

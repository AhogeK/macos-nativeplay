# HDR idle 内存事故：专家第二轮意见落地（Round 3）

日期：2026-11-30  
范围：修复 Round 2 diff 中专家指出的 4 个必改缺陷；加入受控 HDR idle watchdog。  
状态：代码已修改并通过构建/单测；**尚未再跑真实 HDR idle**。

## 1. 本轮修改

### 1.1 `presentInFlight` 改为锁内预留

`presentReadyLoop()` 与 `renderFromDisplayLink()` 现在在 **同一把 `lock`** 内完成：

```swift
guard !ready.isEmpty, presentInFlight < 3 else { ... return }
var readyFrame = ready.removeFirst()
presentInFlight += 1
lock.unlock()
```

不再有“出队后放回 `ready`”的无锁路径。`presentReady()` 不再递增计数；所有未 `commit` 的早退分支（drawable 尺寸不匹配、`makeCommandBuffer` 失败、encoder 失败、`nextDrawable()` 返回 nil）统一调用 `finishPresentReservation()` 递减。`cb.addCompletedHandler` 递减后，在低延迟模式下补充 `presentWake.signal()`，避免被限流的帧等 250ms watchdog。

### 1.2 Swap 基线修复

`baselineSwapMB` 改为 `Double?`，首次采样即使是 `0 MB` 也作为合法基线；之后使用滚动最小值：

```swift
if let baseline = baselineSwapMB {
    baselineSwapMB = min(baseline, sample.swapUsedMB)
} else {
    baselineSwapMB = sample.swapUsedMB
}
```

`MemoryGuard` 绝对 Swap 上限从 6,144 MB 提高到 **12,288 MB**，避免 IDE/Docker/浏览器常驻 5–7 GB Swap 时误杀。

### 1.3 强制退出兜底

`triggerMemoryEmergency()` 仍先在主线程做体面处理：

- 关闭 `wantsExtendedDynamicRangeContent`
- `client.stop()`
- 0.5s 后 `NSApp.terminate(nil)`

同时在 `heartbeatQueue` 上增加不可撤销的 1.5s 硬超时：

```swift
DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 1.5) {
    fflush(stdout)
    fflush(stderr)
    _exit(70)
}
```

WindowServer 卡死、主线程无法执行 `terminate` 时，内核仍会回收该进程的 IOSurface/EDR 资源。

### 1.4 暂停时释放 ready + 遮挡防抖

- `updatePauseState()` 暂停时在锁内取出 `ready` 全部帧并清空，锁外逐个 `releaseSlot`，再 flush `CVMetalTextureCache`。
- `!viewVisible` 增加 **1 秒防抖**：瞬态遮挡不立即暂停；`screenAsleep` 与 `sessionInactive` 仍然 **0ms** 立即暂停。
- `occlusionPauseWork` 在 `viewDidMoveToWindow`/`deinit` 取消。
- `print` 使用的 `viewVisible/screenAsleep/sessionInactive` 先在锁内拷贝到局部变量。

### 1.5 外部 watchdog

新增 `.omp/tools/hdr-idle-watchdog.sh`（不打包进 app）：

- 每 2s：只读 `ps -o rss` + `sysctl vm.swapusage`
- 每 30s：`footprint -p`
- 超线（app +1.5GB / WindowServer +1.5GB / swap +2GB）：抓一次 `vmmap -summary` + heartbeat，随后 `kill -9`
- `bash -n` 通过

## 2. 验证

- `swift build`：通过
- `swift test --filter FramePlanningTests`：17 tests / 4 suites 通过
- `git diff --check`：通过
- `.omp/tools/hdr-idle-watchdog.sh`：`bash -n` 通过
- `Tools/make-app.sh`：`build/PS5Stream.app` build 41
- 本地 `--file` smoke：exit 0，无 `ps5stream-*` 残留
- 未跑真实 HDR idle

## 3. 请专家判断

1. **锁内预留是否完整？**  
   当前所有 `presentReady()` 未 commit 的早退路径都显式减 `presentInFlight`；成功路径由 completion 减。是否还有 `defer`/异常路径会漏减？`finishPresentReservation()` 在 `nextDrawable()` nil 时先减计数再 `releaseSlot`，顺序是否应反过来？

2. **暂停时释放 ready slot 是否安全？**  
   `ready` 中的帧来自已 `commit` 的 pre-render command buffer，但 completion 可能尚未回调。现在暂停时直接 `releaseSlot`，是否可能让 pool 在 GPU 仍读取该纹理时复用？是否应改成“等 `preRenderInFlight == 0` 再释放”的延迟队列？

3. **遮挡防抖的初始行为**  
   窗口首次出现时 `visible` 可能短暂为 false；当前初始 `occlusionPaused=false`，用 1s WorkItem 延迟。是否应该在 app 启动后的前 1 秒强制不暂停，避免首帧黑屏？

4. **硬退出阈值**  
   0.5s `NSApp.terminate` + 1.5s `_exit(70)` 是否合适？`fflush` 后是否还需要 `fsync` 日志文件？强制退出是否会让 `client.stop()` 发出不完整的会话关闭包，导致 PS5 短暂显示“Remote is already in use”？

5. **Swap 12GB 绝对阈值**  
   滚动最小值 + 2GB 增量 + 12GB 绝对上限是否足够覆盖“别的进程先占了 6GB swap”的重度办公机？是否应把绝对上限再提高，或只依赖增量 + 内核 `.critical`？

6. **watchdog 采样频率**  
   每 2s `ps`、每 30s `footprint`、触发时一次 `vmmap` 是否足够？`ps` RSS 是否会在 WindowServer 压缩内存时低估实际 footprint，导致红线太晚？是否应改为每 30s 读取 `Memory`/`compressed` 的 `top -l 1` 采样？

## 附录 A：当前工作区完整 `git diff`

基准：`git diff -- Sources/PS5Stream`。包含 Round 1/2/3 全部工作区修改；新增文件不在 `git diff` 中，见附录 B。

```diff
diff --git a/Sources/PS5Stream/FrameDump.swift b/Sources/PS5Stream/FrameDump.swift
index 098a9e9..c4a81ca 100644
--- a/Sources/PS5Stream/FrameDump.swift
+++ b/Sources/PS5Stream/FrameDump.swift
@@ -35,10 +35,7 @@ enum FrameDump {
     }
 
     private static func capture(_ pb: CVPixelBuffer) {
-        let stamp = ISO8601DateFormatter().string(from: Date())
-            .replacingOccurrences(of: ":", with: "-")
-        let dir = URL(fileURLWithPath: "/tmp/ps5stream-dump-\(stamp)", isDirectory: true)
-        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
+        let dir = TempArtifacts.newDumpDirectory()
 
         let format = CVPixelBufferGetPixelFormatType(pb)
         let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
diff --git a/Sources/PS5Stream/HUDView.swift b/Sources/PS5Stream/HUDView.swift
index e68d32f..675464c 100644
--- a/Sources/PS5Stream/HUDView.swift
+++ b/Sources/PS5Stream/HUDView.swift
@@ -14,6 +14,8 @@ struct HUDMetrics {
     var latencyP95: Double
     var cpuPercent: Double
     var memoryMB: Double
+    var systemFreeMB: Double
+    var swapUsedMB: Double
     var frameMs: Double
     var frameTimes: [Double]
     var frameGen: String = "—"
@@ -28,6 +30,7 @@ final class HUDView: NSView {
     private let display = NSTextField(labelWithString: "")
     private let fps = NSTextField(labelWithString: "")
     private let detail = NSTextField(labelWithString: "")
+    private let memory = NSTextField(labelWithString: "")
     private let frameLine = NSTextField(labelWithString: "")
     private let future = NSTextField(labelWithString: "")
     private let graph = FrameGraphView(frame: .zero)
@@ -39,7 +42,7 @@ final class HUDView: NSView {
         layer?.cornerRadius = 8
         layer?.masksToBounds = true
 
-        for label in [chip, stream, display, fps, detail, frameLine, future] {
+        for label in [chip, stream, display, fps, detail, memory, frameLine, future] {
             label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
             label.textColor = .white
             label.lineBreakMode = .byClipping
@@ -57,7 +60,7 @@ final class HUDView: NSView {
         let displayRow = NSStackView(views: [fps, NSView(), display])
         displayRow.orientation = .horizontal
         displayRow.spacing = 8
-        let stack = NSStackView(views: [top, displayRow, detail, frameLine, future, graph])
+        let stack = NSStackView(views: [top, displayRow, detail, memory, frameLine, future, graph])
         stack.orientation = .vertical
         stack.alignment = .leading
         stack.spacing = 4
@@ -86,8 +89,10 @@ final class HUDView: NSView {
         let gpu = metrics.gpuPercent.map {
             String(format: "GPU %.2f ms · %.0f%%", metrics.gpuMs, $0)
         } ?? String(format: "GPU %.2f ms · —", metrics.gpuMs)
-        detail.stringValue = String(format: "%@ · CPU %.0f%% · MEM %.0f MB",
-                                   gpu, metrics.cpuPercent, metrics.memoryMB)
+        detail.stringValue = String(format: "%@ · CPU %.0f%%", gpu, metrics.cpuPercent)
+        memory.stringValue = String(format: "MEM %.0f MB · SYS %.1f GB free · SWAP %.1f GB",
+                                    metrics.memoryMB, metrics.systemFreeMB / 1024,
+                                    metrics.swapUsedMB / 1024)
         let latency = metrics.latencyP50 > 0
             ? String(format: "%.0f/%.0f", metrics.latencyP50, metrics.latencyP95)
             : "—/—"
diff --git a/Sources/PS5Stream/Microphone.swift b/Sources/PS5Stream/Microphone.swift
index f896c9a..46c4a20 100644
--- a/Sources/PS5Stream/Microphone.swift
+++ b/Sources/PS5Stream/Microphone.swift
@@ -53,6 +53,10 @@ final class Microphone {
         }
         guard let samples = out.int16ChannelData?[0] else { return }
         pending.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(out.frameLength) * 2))
+        let maxPending = 4_800 * 2  // 100 ms of stereo audio; a blocked consumer must not grow forever
+        if pending.count > maxPending {
+            pending.removeFirst(pending.count - maxPending)
+        }
         let frame = 480 * 2
         while pending.count >= frame {
             pending.withUnsafeBufferPointer { onFrame?($0.baseAddress!) }
diff --git a/Sources/PS5Stream/PerformanceSampler.swift b/Sources/PS5Stream/PerformanceSampler.swift
index 71ccbeb..f51a686 100644
--- a/Sources/PS5Stream/PerformanceSampler.swift
+++ b/Sources/PS5Stream/PerformanceSampler.swift
@@ -10,6 +10,8 @@ struct PerformanceSample {
     var cpuPercent: Double
     var gpuPercent: Double?
     var memoryMB: Double
+    var systemFreeMB: Double
+    var swapUsedMB: Double
 }
 
 final class PerformanceSampler {
@@ -51,7 +53,28 @@ final class PerformanceSampler {
             }
         }
         let memory = result == KERN_SUCCESS ? Double(vm.phys_footprint) / 1_048_576 : 0
-        return PerformanceSample(cpuPercent: percent, gpuPercent: Self.gpuUtilization(), memoryMB: memory)
+        let pressure = Self.systemMemory()
+        return PerformanceSample(cpuPercent: percent, gpuPercent: Self.gpuUtilization(),
+                                 memoryMB: memory, systemFreeMB: pressure.free,
+                                 swapUsedMB: pressure.swap)
+    }
+
+    private static func systemMemory() -> (free: Double, swap: Double) {
+        var stats = vm_statistics64()
+        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
+        let result = withUnsafeMutablePointer(to: &stats) {
+            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
+                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
+            }
+        }
+        let pageMB = Double(vm_kernel_page_size) / 1_048_576
+        let free = result == KERN_SUCCESS
+            ? Double(stats.free_count + stats.inactive_count) * pageMB : 0
+        var swap = xsw_usage()
+        var swapSize = MemoryLayout<xsw_usage>.size
+        let swapResult = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)
+        let swapMB = swapResult == 0 ? Double(swap.xsu_used) / 1_048_576 : 0
+        return (free, swapMB)
     }
 
     /// IOAccelerator exposes the same "Device Utilization %" the Metal HUD reports.
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 277c5e8..1abe51b 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -11,6 +11,7 @@ import FramePlanning
 import Metal
 import QuartzCore
 import simd
+import Darwin
 
 private let shaderSource = """
 #include <metal_stdlib>
@@ -107,6 +108,12 @@ final class RenderView: NSView {
     private var activity: NSObjectProtocol?
     private var occlusionObserver: NSObjectProtocol?
     private var viewVisible = true
+    private var workspaceObservers: [NSObjectProtocol] = []
+    private var screenAsleep = false
+    private var sessionInactive = false
+    private var renderingPaused = false
+    private var occlusionPaused = false
+    private var occlusionPauseWork: DispatchWorkItem?
     private var presentLock = NSLock()
     private lazy var renderQueue = DispatchQueue(label: "ps5stream.render", qos: .userInteractive)
     private let renderWake = DispatchSemaphore(value: 0)
@@ -165,6 +172,9 @@ final class RenderView: NSView {
     private var latencySamples: [Double] = []
     private var hudFrameTimes: [Double] = []
     private let performanceSampler = PerformanceSampler()
+    private let heartbeatSampler = PerformanceSampler()
+    private var baselineSwapMB: Double?
+    private var memoryPressureSource: DispatchSourceMemoryPressure?
 
     private let telemetryQueue = DispatchQueue(label: "ps5stream.telemetry", qos: .userInitiated)
     private let heartbeatQueue = DispatchQueue(label: "ps5stream.heartbeat", qos: .utility)
@@ -194,16 +204,23 @@ final class RenderView: NSView {
     private var presCallbacks = 0
     private var presTimeZeroFallbacks = 0
     private var presented = 0
+    /// Hard caps for native resources that are otherwise released by callbacks. If the
+    /// compositor stops completing, no new work is admitted until a callback catches up.
+    private var preRenderInFlight = 0
+    private var presentInFlight = 0
+    private var lastTextureCacheFlush: CFTimeInterval = 0
     private var gpuMsSum = 0.0
     private var lastStats = CACurrentMediaTime()
     /// Backlog streaks (limit edge and stuck one-frame) that drive the drain rule.
     private var nativeDrainState = NativeDrainPolicy.State()
     /// Beats the drain rule lets past the presentation gate.
     private var nativeDrainBeats = 0
+    private var memoryGuardTripped = false
 
     /// Bounded rings keep a long run flat in memory; capacity covers about a minute at 60 fps.
     private static let percentileCapacity = 4096
     var extraStats: ((Double) -> String)?
+    var onMemoryPressure: (() -> Void)?
 
     // MARK: - Settings (keys and the settings panel both go through these)
 
@@ -248,7 +265,10 @@ final class RenderView: NSView {
     override init(frame: NSRect) {
         readyPool = ReadyTexturePool(device: device, capacity: 2)
         super.init(frame: frame)
-        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
+        let cacheAttributes: [CFString: Any] = [
+            kCVMetalTextureCacheMaximumTextureAgeKey: 0.5
+        ]
+        CVMetalTextureCacheCreate(nil, cacheAttributes as CFDictionary, device, nil, &textureCache)
 
         metalLayer.device = device
         metalLayer.pixelFormat = .rgba16Float
@@ -287,6 +307,14 @@ final class RenderView: NSView {
             options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
             reason: "PS5Stream remote video presentation")
         let heartbeat = DispatchSource.makeTimerSource(queue: heartbeatQueue)
+        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.critical], queue: heartbeatQueue)
+        pressure.setEventHandler { [weak self] in
+            guard let self else { return }
+            self.triggerMemoryEmergency("kernel memory pressure critical",
+                                        sample: self.heartbeatSampler.sample())
+        }
+        pressure.resume()
+        memoryPressureSource = pressure
         heartbeat.schedule(deadline: .now() + 1, repeating: 1)
         heartbeat.setEventHandler { [weak self] in self?.heartbeatTick() }
         heartbeat.resume()
@@ -300,8 +328,15 @@ final class RenderView: NSView {
 
     deinit {
         heartbeatTimer?.cancel()
+        try? FileManager.default.removeItem(at: TempArtifacts.heartbeatURL)
         displayLink?.invalidate()
+        memoryPressureSource?.cancel()
+        memoryPressureSource = nil
+        occlusionPauseWork?.cancel()
+        occlusionPauseWork = nil
         if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
+        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
+        workspaceObservers.removeAll()
         if let activity { ProcessInfo.processInfo.endActivity(activity) }
         lock.lock()
         renderStop = true
@@ -345,68 +380,76 @@ final class RenderView: NSView {
     private func startRenderLoop() {
         renderQueue.async { [weak self] in
             while true {
-                guard let self else { return }
-                self.renderWake.wait()
-                // Coalesce display-link ticks that arrived while a frame was being encoded.
-                while self.renderWake.wait(timeout: .now()) == .success {}
-                self.lock.lock()
-                if self.renderStop { self.lock.unlock(); return }
-                guard self.cachedHasWindow else {
+                var stop = false
+                autoreleasepool {
+                    guard let self else { stop = true; return }
+                    self.renderWake.wait()
+                    // Coalesce display-link ticks that arrived while a frame was being encoded.
+                    while self.renderWake.wait(timeout: .now()) == .success {}
+                    self.lock.lock()
+                    if self.renderStop { self.lock.unlock(); stop = true; return }
+                    guard self.cachedHasWindow else { self.lock.unlock(); return }
+                    let paused = self.renderingPaused
+                    let tickAt = self.renderRequestedAt
+                    let targetAt = self.renderTargetAt
+                    let duration = self.renderLinkDuration
                     self.lock.unlock()
-                    continue
+                    guard !paused, tickAt > 0 else { return }
+                    self.renderFromDisplayLink(tickAt: tickAt, targetAt: targetAt, duration: duration)
                 }
-                let tickAt = self.renderRequestedAt
-                let targetAt = self.renderTargetAt
-                let duration = self.renderLinkDuration
-                self.lock.unlock()
-                guard tickAt > 0 else { continue }
-                self.renderFromDisplayLink(tickAt: tickAt, targetAt: targetAt, duration: duration)
+                if stop { return }
             }
         }
     }
     private func startPreRenderLoop() {
         preRenderQueue.async { [weak self] in
             while true {
-                guard let self else { return }
-                self.preRenderWake.wait()
-                while self.preRenderWake.wait(timeout: .now()) == .success {}
-                self.lock.lock()
-                if self.renderStop { self.lock.unlock(); return }
-                let hasPending = !self.pending.isEmpty
-                let out = self.cachedDrawableSize
-                let can = self.cachedHasWindow
-                self.lock.unlock()
-                guard can, hasPending, out.width > 0, out.height > 0 else { continue }
-                self.lock.lock()
-                let readyDepth = self.ready.count
-                self.lock.unlock()
-                guard readyDepth == 0 else { continue }
-                guard self.readyPool.ensure(width: out.width, height: out.height,
-                                            format: .rgba16Float),
-                      let slot = self.readyPool.borrow() else { continue }
-                self.lock.lock()
-                guard !self.pending.isEmpty else {
+                var stop = false
+                autoreleasepool {
+                    guard let self else { stop = true; return }
+                    self.preRenderWake.wait()
+                    while self.preRenderWake.wait(timeout: .now()) == .success {}
+                    self.lock.lock()
+                    if self.renderStop { self.lock.unlock(); stop = true; return }
+                    let hasPending = !self.pending.isEmpty
+                    let out = self.cachedDrawableSize
+                    let can = self.cachedHasWindow
+                    let paused = self.renderingPaused
                     self.lock.unlock()
-                    self.releaseSlot(slot)
-                    continue
-                }
-                var frame = self.pending.removeFirst()
-                self.lock.unlock()
-                frame.emittedAt = CACurrentMediaTime()
-                if let readyFrame = self.preRender(frame: frame, slot: slot, out: out) {
+                    guard can, hasPending, !paused, out.width > 0, out.height > 0 else { return }
                     self.lock.lock()
-                    self.ready.append(readyFrame)
-                    self.readyPool.markReadyForPresent(slot)
-                    let low = self.lowLatency
+                    let readyDepth = self.ready.count
+                    let tooMany = self.preRenderInFlight >= 2
                     self.lock.unlock()
-                    if low { self.presentWake.signal() }
-                } else {
-                    self.releaseSlot(slot)
+                    guard readyDepth == 0, !tooMany else { return }
+                    guard self.readyPool.ensure(width: out.width, height: out.height,
+                                                format: .rgba16Float),
+                          let slot = self.readyPool.borrow() else { return }
+                    self.lock.lock()
+                    guard !self.pending.isEmpty else {
+                        self.lock.unlock()
+                        self.releaseSlot(slot)
+                        return
+                    }
+                    var frame = self.pending.removeFirst()
+                    self.lock.unlock()
+                    frame.emittedAt = CACurrentMediaTime()
+                    if let readyFrame = self.preRender(frame: frame, slot: slot, out: out) {
+                        self.lock.lock()
+                        self.ready.append(readyFrame)
+                        self.readyPool.markReadyForPresent(slot)
+                        let low = self.lowLatency
+                        self.lock.unlock()
+                        if low { self.presentWake.signal() }
+                    } else {
+                        self.releaseSlot(slot)
+                    }
+                    self.lock.lock()
+                    let more = !self.pending.isEmpty
+                    self.lock.unlock()
+                    if more { self.preRenderWake.signal() }
                 }
-                self.lock.lock()
-                let more = !self.pending.isEmpty
-                self.lock.unlock()
-                if more { self.preRenderWake.signal() }
+                if stop { return }
             }
         }
     }
@@ -415,74 +458,92 @@ final class RenderView: NSView {
     private func startPresentLoop() {
         presentQueue.async { [weak self] in
             while true {
-                guard let self else { return }
-                self.presentWake.wait()
-                while self.presentWake.wait(timeout: .now()) == .success {}
-                self.lock.lock()
-                if self.renderStop { self.lock.unlock(); return }
-                let low = self.lowLatency
-                self.lock.unlock()
-                guard low else { continue }
-                self.presentReadyLoop()
+                var stop = false
+                autoreleasepool {
+                    guard let self else { stop = true; return }
+                    self.presentWake.wait()
+                    while self.presentWake.wait(timeout: .now()) == .success {}
+                    self.lock.lock()
+                    if self.renderStop { self.lock.unlock(); stop = true; return }
+                    let low = self.lowLatency
+                    let paused = self.renderingPaused
+                    self.lock.unlock()
+                    guard low, !paused else { return }
+                    self.presentReadyLoop()
+                }
+                if stop { return }
             }
         }
     }
 
     private func presentReadyLoop() {
         while true {
-            lock.lock()
-            guard lowLatency, !ready.isEmpty else { lock.unlock(); return }
-            var readyFrame = ready.removeFirst()
-            let now = CACurrentMediaTime()
-            switch lowLatencyPacer.decide(now: now) {
-            case .hold(let until):
-                ready.insert(readyFrame, at: 0)
-                pacerHolds += 1
+            var finished = false
+            autoreleasepool {
+                lock.lock()
+                guard lowLatency, !renderingPaused, !ready.isEmpty else {
+                    lock.unlock()
+                    finished = true
+                    return
+                }
+                let now = CACurrentMediaTime()
+                switch lowLatencyPacer.decide(now: now) {
+                case .hold(let until):
+                    pacerHolds += 1
+                    lock.unlock()
+                    let delay = max(0, until - now)
+                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) { [weak self] in
+                        self?.presentWake.signal()
+                    }
+                    finished = true
+                    return
+                case .commit:
+                    break
+                }
+                // Reserve the present slot before touching the drawable. The ready frame stays in
+                // the queue until the reservation succeeds, so there is no unlocked re-insert path.
+                guard presentInFlight < 3 else {
+                    lock.unlock()
+                    finished = true
+                    return
+                }
+                var readyFrame = ready.removeFirst()
+                presentInFlight += 1
                 lock.unlock()
-                let delay = max(0, until - now)
-                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) { [weak self] in
-                    self?.presentWake.signal()
+                readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
+                readyPool.markBorrowedByPresent(readyFrame.slot)
+                readyFrame.frame.emittedAt = now
+                readyFrame.frame.trace.markTick(now)
+                readyFrame.frame.trace.markTarget(now)
+                readyFrame.frame.trace.markDrawableRequested(now)
+                presentLock.lock()
+                guard let drawable = metalLayer.nextDrawable() else {
+                    presentLock.unlock()
+                    finishPresentReservation()
+                    releaseSlot(readyFrame.slot)
+                    lock.lock()
+                    noDrawable += 1
+                    dropped += 1
+                    lock.unlock()
+                    finished = true
+                    return
                 }
-                return
-            case .commit:
-                break
-            }
-            lock.unlock()
-            readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
-            readyPool.markBorrowedByPresent(readyFrame.slot)
-            readyFrame.frame.emittedAt = now
-            readyFrame.frame.trace.markTick(now)
-            readyFrame.frame.trace.markTarget(now)
-            readyFrame.frame.trace.markDrawableRequested(now)
-            presentLock.lock()
-            guard let drawable = metalLayer.nextDrawable() else {
+                readyFrame.frame.trace.markDrawableAcquired(CACurrentMediaTime())
+                let rendered = presentReady(readyFrame, drawable: drawable)
                 presentLock.unlock()
-                releaseSlot(readyFrame.slot)
                 lock.lock()
-                noDrawable += 1
-                dropped += 1
-                let retry = lowLatency && (!ready.isEmpty || !pending.isEmpty)
-                lock.unlock()
-                if retry {
-                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.002) { [weak self] in
-                        self?.presentWake.signal()
-                    }
+                if rendered {
+                    lowLatencyPacer.noteCommitted(CACurrentMediaTime())
+                } else {
+                    dropped += 1
                 }
-                return
-            }
-            readyFrame.frame.trace.markDrawableAcquired(CACurrentMediaTime())
-            let rendered = presentReady(readyFrame, drawable: drawable)
-            presentLock.unlock()
-            lock.lock()
-            if rendered {
-                lowLatencyPacer.noteCommitted(CACurrentMediaTime())
-            } else {
-                dropped += 1
+                lock.unlock()
             }
-            lock.unlock()
+            if finished { return }
         }
     }
 
+
     func setLowLatency(_ on: Bool) {
         lock.lock()
         guard on != lowLatency else { lock.unlock(); return }
@@ -541,7 +602,7 @@ final class RenderView: NSView {
     private func renderFromDisplayLink(tickAt: CFTimeInterval, targetAt: CFTimeInterval,
                                        duration: CFTimeInterval) {
         lock.lock()
-        guard !renderStop, cachedHasWindow else { lock.unlock(); return }
+        guard !renderStop, !renderingPaused, cachedHasWindow else { lock.unlock(); return }
         guard !lowLatency else { lock.unlock(); return }
         // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
         // Pacing reads only the display link's target clock: the present blit after the fact can
@@ -556,23 +617,19 @@ final class RenderView: NSView {
                 return
             }
         }
-        guard !ready.isEmpty else {
+        guard !ready.isEmpty, presentInFlight < 3 else {
             skipNoPending += 1
             lock.unlock()
             return
         }
         var readyFrame = ready.removeFirst()
+        presentInFlight += 1
         let backlogAfterPop = ready.count
         lock.unlock()
-        readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
-        readyPool.markBorrowedByPresent(readyFrame.slot)
-        readyFrame.frame.emittedAt = tickAt
-        readyFrame.frame.trace.markTick(tickAt)
-        readyFrame.frame.trace.markTarget(targetAt)
-        readyFrame.frame.trace.markDrawableRequested(CACurrentMediaTime())
         presentLock.lock()
         guard let drawable = metalLayer.nextDrawable() else {
             presentLock.unlock()
+            finishPresentReservation()
             releaseSlot(readyFrame.slot)
             lock.lock()
             noDrawable += 1
@@ -642,6 +699,10 @@ final class RenderView: NSView {
         super.viewDidMoveToWindow()
         cacheGeometry()
         fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
+        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
+        workspaceObservers.removeAll()
+        occlusionPauseWork?.cancel()
+        occlusionPauseWork = nil
         if let occlusionObserver {
             NotificationCenter.default.removeObserver(occlusionObserver)
             self.occlusionObserver = nil
@@ -660,19 +721,93 @@ final class RenderView: NSView {
         lock.lock()
         viewVisible = visible
         lock.unlock()
+        occlusionPaused = false
         occlusionObserver = NotificationCenter.default.addObserver(
             forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
         ) { [weak self] note in
             guard let window = note.object as? NSWindow else { return }
-            self?.lock.lock()
-            self?.viewVisible = window.occlusionState.contains(.visible)
-            self?.lock.unlock()
+            self?.handleOcclusionChange(window.occlusionState.contains(.visible))
+        }
+        let workspace = NSWorkspace.shared.notificationCenter
+        workspaceObservers = [
+            (NSWorkspace.screensDidSleepNotification, true),
+            (NSWorkspace.screensDidWakeNotification, false),
+            (NSWorkspace.sessionDidResignActiveNotification, true),
+            (NSWorkspace.sessionDidBecomeActiveNotification, false),
+        ].map { name, sleeping in
+            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
+                guard let self else { return }
+                if name == NSWorkspace.screensDidSleepNotification ||
+                    name == NSWorkspace.screensDidWakeNotification {
+                    self.screenAsleep = sleeping
+                } else {
+                    self.sessionInactive = sleeping
+                }
+                self.updatePauseState()
+            }
         }
+        handleOcclusionChange(visible)
         guard displayLink == nil else { return }
         let dl = self.displayLink(target: self, selector: #selector(displayLinkTick(_:)))
         dl.preferredFrameRateRange = preferredFrameRateRange()
         dl.add(to: .main, forMode: .common)
         displayLink = dl
+        lock.lock()
+        dl.isPaused = renderingPaused
+        lock.unlock()
+    }
+
+    /// Stops submitting EDR frames while the screen is asleep, the session is inactive, or the
+    /// window is occluded. The network/decode path stays alive so the PS5 session does not drop.
+    private func updatePauseState() {
+        lock.lock()
+        let paused = occlusionPaused || screenAsleep || sessionInactive
+        let changed = paused != renderingPaused
+        renderingPaused = paused
+        var discarded: [ReadyFrame] = []
+        if paused {
+            pending.removeAll(keepingCapacity: true)
+            discarded = ready
+            ready.removeAll(keepingCapacity: true)
+        }
+        let visibleNow = viewVisible
+        let asleepNow = screenAsleep
+        let inactiveNow = sessionInactive
+        lock.unlock()
+        for frame in discarded { releaseSlot(frame.slot) }
+        guard changed else { return }
+        displayLink?.isPaused = paused
+        if paused {
+            CVMetalTextureCacheFlush(textureCache, 0)
+            print("render: paused (visible \(visibleNow), screen asleep \(asleepNow), session inactive \(inactiveNow))")
+        } else {
+            print("render: resumed")
+            renderWake.signal()
+            preRenderWake.signal()
+            presentWake.signal()
+        }
+    }
+
+    /// A transient `visible=false` happens during Space/full-screen animations; wait one second
+    /// before treating the window as truly occluded. Screen sleep/session changes are immediate.
+    private func handleOcclusionChange(_ visible: Bool) {
+        lock.lock()
+        viewVisible = visible
+        lock.unlock()
+        occlusionPauseWork?.cancel()
+        occlusionPauseWork = nil
+        guard !visible else {
+            occlusionPaused = false
+            updatePauseState()
+            return
+        }
+        let work = DispatchWorkItem { [weak self] in
+            guard let self else { return }
+            self.occlusionPaused = true
+            self.updatePauseState()
+        }
+        occlusionPauseWork = work
+        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
     }
 
     private func preferredFrameRateRange() -> CAFrameRateRange {
@@ -709,6 +844,7 @@ final class RenderView: NSView {
         let now = CACurrentMediaTime()
         trace.markEnqueued(now)
         lock.lock()
+        if renderingPaused { lock.unlock(); return }
         lastWatchdogDecodeAt = decodeAt
         lastWatchdogEmitAt = now
         if frameGapSince > 0 {
@@ -768,6 +904,7 @@ final class RenderView: NSView {
         let readyCount = ready.count
         let available = readyPool.available
         let low = lowLatency
+        let hdr = hdrActive
         let lastRecord = lastStats
         let visible = viewVisible
         let noDrawableNow = noDrawable
@@ -784,6 +921,8 @@ final class RenderView: NSView {
             lastPresentProgressAt = now
             watchdogWakes += 1
         }
+        let preInFlight = preRenderInFlight
+        let presentInFlightNow = presentInFlight
         lock.unlock()
         if stalled {
             Stage0Trace.shared.event(String(format: "watchdog forced wake ready %d avail %d pending %d cb %d/%d",
@@ -800,16 +939,30 @@ final class RenderView: NSView {
         let emitAge = emit > 0 ? now - emit : 0
         let recordAge = now - lastRecord
         let line = String(format:
-            "heartbeat: record age %.1f s, decode age %.1f s, emit age %.1f s, link ticks %d, taken %d, pending %d, ready %d, avail %d, low %@, visible %@, cb c/e/x %d/%d/%d, present cb/fb %d/%d, throttle/pending %d/%d, fail d/t/c/e %d/%d/%d/%d, no_drawable %d, slot %@, pacerHold %@, pacerAgeMs %.1f, cbState %@/%@",
+            "heartbeat: record age %.1f s, decode age %.1f s, emit age %.1f s, link ticks %d, taken %d, pending %d, ready %d, avail %d, low %@, hdr %@, inFlight %d/%d, visible %@, cb c/e/x %d/%d/%d, present cb/fb %d/%d, throttle/pending %d/%d, fail d/t/c/e %d/%d/%d/%d, no_drawable %d, slot %@, pacerHold %@, pacerAgeMs %.1f, cbState %@/%@",
             recordAge, decodeAge, emitAge, ticksNow, takenNow, pendingCount,
-            readyCount, available, low ? "yes" : "no",
-            visible ? "yes" : "no", committed, completed, statusErrors, presents, fallbacks,
+            readyCount, available, low ? "yes" : "no", hdr ? "yes" : "no",
+            preInFlight, presentInFlightNow, visible ? "yes" : "no",
+            committed, completed, statusErrors, presents, fallbacks,
             throttled, noPending, failures[0], failures[1], failures[2], failures[3],
             noDrawableNow, slotState, pacerHoldActive ? "yes" : "no", pacerAgeMs, cbState, cbError)
-        try? line.write(toFile: "/tmp/ps5stream.heartbeat", atomically: true, encoding: .utf8)
+        try? line.write(toFile: TempArtifacts.heartbeatURL.path, atomically: true, encoding: .utf8)
         if recordAge > 1.5 || decodeAge > 0.5 || emitAge > 0.5 || statusErrors > 0 {
             print(line)
         }
+        let sample = heartbeatSampler.sample()
+        if let baseline = baselineSwapMB {
+            baselineSwapMB = min(baseline, sample.swapUsedMB)
+        } else {
+            baselineSwapMB = sample.swapUsedMB
+        }
+        if !memoryGuardTripped,
+           MemoryGuard.shouldStop(ownMB: sample.memoryMB,
+                                  systemFreeMB: sample.systemFreeMB,
+                                  swapUsedMB: sample.swapUsedMB,
+                                  baselineSwapMB: baselineSwapMB) {
+            triggerMemoryEmergency("heartbeat", sample: sample)
+        }
     }
 
     // MARK: - Frame description
@@ -906,6 +1059,11 @@ final class RenderView: NSView {
         let tenBit = info.isTenBit
         let lumaFormat: MTLPixelFormat = tenBit ? .r16Unorm : .r8Unorm
         let chromaFormat: MTLPixelFormat = tenBit ? .rg16Unorm : .rg8Unorm
+        let cacheNow = CACurrentMediaTime()
+        if cacheNow - lastTextureCacheFlush >= 1 {
+            lastTextureCacheFlush = cacheNow
+            CVMetalTextureCacheFlush(textureCache, 0)
+        }
         var lumaRef: CVMetalTexture?, chromaRef: CVMetalTexture?
         CVMetalTextureCacheCreateTextureFromImage(
             nil, textureCache, pb, nil, lumaFormat, srcW, srcH, 0, &lumaRef)
@@ -1018,10 +1176,12 @@ final class RenderView: NSView {
             if let self {
                 self.lock.lock()
                 self.cbCompleted += 1
+                self.preRenderInFlight = max(0, self.preRenderInFlight - 1)
                 self.lastCBStatus = String(describing: cb.status)
                 self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
                 if cb.status != .completed { self.cbStatusErrors += 1 }
                 self.lock.unlock()
+                self.preRenderWake.signal()
             }
             self?.telemetryQueue.async { [weak self] in
                 self?.record(gpuMs: ms, latencyMs: latency, mode: mode,
@@ -1029,6 +1189,7 @@ final class RenderView: NSView {
             }
         }
         lock.lock()
+        preRenderInFlight += 1
         cbCommitted += 1
         lock.unlock()
         readyPool.markInFlightPreRender(slot)
@@ -1042,6 +1203,7 @@ final class RenderView: NSView {
         guard drawable.texture.width == ready.out.width,
               drawable.texture.height == ready.out.height else {
             releaseSlot(ready.slot)
+            finishPresentReservation()
             return false
         }
         guard let cb = queue.makeCommandBuffer() else {
@@ -1049,6 +1211,7 @@ final class RenderView: NSView {
             failCommandBuffer += 1
             lock.unlock()
             releaseSlot(ready.slot)
+            finishPresentReservation()
             return false
         }
         let pass = MTLRenderPassDescriptor()
@@ -1061,6 +1224,7 @@ final class RenderView: NSView {
             failEncoder += 1
             lock.unlock()
             releaseSlot(ready.slot)
+            finishPresentReservation()
             return false
         }
         encoder.setViewport(MTLViewport(
@@ -1121,9 +1285,12 @@ final class RenderView: NSView {
                 self.lock.lock()
                 self.lastCBStatus = String(describing: cb.status)
                 self.cbCompleted += 1
+                self.presentInFlight = max(0, self.presentInFlight - 1)
+                let low = self.lowLatency
                 if cb.status != .completed { self.cbStatusErrors += 1 }
                 self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
                 self.lock.unlock()
+                if low { self.presentWake.signal() }
             }
             self?.releaseSlot(ready.slot)
         }
@@ -1136,12 +1303,25 @@ final class RenderView: NSView {
         cb.commit()
         return true
     }
+
+    private func finishPresentReservation() {
+        lock.lock()
+        presentInFlight = max(0, presentInFlight - 1)
+        let low = lowLatency
+        lock.unlock()
+        if low { presentWake.signal() }
+    }
     private func releaseSlot(_ slot: ReadyTexturePool.Slot) {
         readyPool.giveBack(slot)
         preRenderWake.signal()
     }
     private func appendWatchdogLog(_ text: String) {
         let path = NSHomeDirectory() + "/Library/Logs/PS5Stream-watchdog.log"
+        let fm = FileManager.default
+        if let attrs = try? fm.attributesOfItem(atPath: path),
+           let size = attrs[.size] as? NSNumber, size.intValue > 1_000_000 {
+            try? fm.removeItem(atPath: path)
+        }
         let entry = "\(Date().ISO8601Format()) \(text)\n"
         if let handle = FileHandle(forWritingAtPath: path) {
             handle.seekToEndOfFile()
@@ -1152,6 +1332,35 @@ final class RenderView: NSView {
         }
     }
 
+    /// Called from the independent heartbeat or the kernel pressure source. It must not depend on
+    /// GPU completion callbacks, because those are exactly what stops during a compositor stall.
+    private func triggerMemoryEmergency(_ reason: String, sample: PerformanceSample?) {
+        lock.lock()
+        guard !memoryGuardTripped else { lock.unlock(); return }
+        memoryGuardTripped = true
+        renderStop = true
+        pending.removeAll(keepingCapacity: true)
+        ready.removeAll(keepingCapacity: true)
+        lock.unlock()
+        CVMetalTextureCacheFlush(textureCache, 0)
+        if let sample {
+            print(String(format: "render: MEMORY EMERGENCY %@: own %.0f MB, free %.0f MB, swap %.0f MB",
+                         reason, sample.memoryMB, sample.systemFreeMB, sample.swapUsedMB))
+        } else {
+            print("render: MEMORY EMERGENCY \(reason)")
+        }
+        Stage0Trace.shared.event("memory emergency \(reason)")
+        DispatchQueue.main.async { [weak self] in
+            self?.metalLayer.wantsExtendedDynamicRangeContent = false
+            self?.onMemoryPressure?()
+        }
+        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 1.5) {
+            fflush(stdout)
+            fflush(stderr)
+            _exit(70)
+        }
+    }
+
     private func percentilePair(_ values: [Double]) -> String {
         guard !values.isEmpty else { return "—" }
         let sorted = values.sorted()
@@ -1225,6 +1434,8 @@ final class RenderView: NSView {
             latencyP95: screenLatency.p95,
             cpuPercent: perf.cpuPercent,
             memoryMB: perf.memoryMB,
+            systemFreeMB: perf.systemFreeMB,
+            swapUsedMB: perf.swapUsedMB,
             frameMs: graph.last ?? (1000 / max(shownFPS, 1)),
             frameTimes: graph,
             latencyMode: modeName,
diff --git a/Sources/PS5Stream/Stage0Trace.swift b/Sources/PS5Stream/Stage0Trace.swift
index d467acd..ada6af2 100644
--- a/Sources/PS5Stream/Stage0Trace.swift
+++ b/Sources/PS5Stream/Stage0Trace.swift
@@ -290,10 +290,11 @@ final class Stage0Trace {
         lock.unlock()
 
         dumpQueue.async {
-            let path = "/tmp/ps5stream-stall-\(Int(Date().timeIntervalSince1970)).log"
+            let path = TempArtifacts.stallLogURL().path
             let header = "Stage 0 stall: \(reason)\n"
             let body = copy.joined(separator: "\n") + "\n"
             try? (header + body).write(toFile: path, atomically: true, encoding: .utf8)
+            TempArtifacts.pruneStallLogs()
             print("stage0: dumped stall trace \(path)")
         }
     }
diff --git a/Sources/PS5Stream/main.swift b/Sources/PS5Stream/main.swift
index 0ca4bd1..3cdc896 100644
--- a/Sources/PS5Stream/main.swift
+++ b/Sources/PS5Stream/main.swift
@@ -162,6 +162,16 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
         view.setHUDEnabled(options.hudEnabled)
         view.setHUDOpacity(options.hudOpacity)
         if options.dumpFrame { view.armFrameDump() }
+        view.onMemoryPressure = { [weak self] in
+            guard let self else { return }
+            self.streaming = false
+            self.client.stop()
+            print("app: memory guard stopped the stream to protect the system")
+            self.window?.title = "PS5Stream — stopped: memory pressure"
+            // Releasing the stream is not enough when WindowServer owns the EDR surfaces;
+            // terminate this process so every IOSurface and CAMetalLayer is torn down.
+            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
+        }
         let container = VideoContainer(video: view)
         if let index = options.testOverlayScreen {
             if NSScreen.screens.indices.contains(index) {
@@ -523,6 +533,7 @@ func redirectOutputIfDetached() {
     freopen(path, "a", stderr)
 }
 
+TempArtifacts.cleanup()
 redirectOutputIfDetached()
 setvbuf(stdout, nil, _IOLBF, 0)
 let options = Options(CommandLine.arguments)

```

## 附录 B：新增文件完整内容

### `Sources/PS5Stream/TempArtifacts.swift`

```swift
import Foundation

/// Bounded scratch artifacts. Diagnostics are useful, but an unattended stream must not turn
/// `/tmp` into an append-only dump: every directory/log is pruned by age and by count.
enum TempArtifacts {
    private static let fm = FileManager.default
    private static let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
    private static let maxAge: TimeInterval = 24 * 60 * 60
    private static let maxDumps = 4
    private static let maxStallLogs = 8

    static func cleanup() {
        prune(prefix: "ps5stream-dump-", keep: maxDumps)
        prune(prefix: "ps5stream-stall-", keep: maxStallLogs)
        prune(prefix: "ps5stream.heartbeat", keep: 1)
    }

    static func newDumpDirectory() -> URL {
        prune(prefix: "ps5stream-dump-", keep: maxDumps - 1)
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let dir = root.appendingPathComponent("ps5stream-dump-\(stamp)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func stallLogURL() -> URL {
        prune(prefix: "ps5stream-stall-", keep: maxStallLogs - 1)
        return root.appendingPathComponent("ps5stream-stall-\(Int(Date().timeIntervalSince1970)).log")
    }

    static func pruneStallLogs() {
        prune(prefix: "ps5stream-stall-", keep: maxStallLogs)
    }

    static var heartbeatURL: URL {
        root.appendingPathComponent("ps5stream.heartbeat")
    }

    private static func prune(prefix: String, keep: Int) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return }
        let matches = urls
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { lhs, rhs in
                let left = (try? lhs.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                let right = (try? rhs.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                return left > right
            }
        var kept = 0
        for url in matches {
            let date = (try? url.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            let stale = Date().timeIntervalSince(date) > maxAge
            if stale || kept >= max(0, keep) {
                try? fm.removeItem(at: url)
            } else {
                kept += 1
            }
        }
    }
}

```

### `Sources/PS5Stream/MemoryGuard.swift`

```swift
enum MemoryGuard {
    static let ownLimitMB: Double = 1_200
    static let systemFreeLimitMB: Double = 256
    static let swapDeltaLimitMB: Double = 2_048
    static let swapAbsoluteLimitMB: Double = 12_288

    static func shouldStop(ownMB: Double, systemFreeMB: Double, swapUsedMB: Double,
                           baselineSwapMB: Double?) -> Bool {
        if ownMB >= ownLimitMB { return true }
        if swapUsedMB >= swapAbsoluteLimitMB { return true }
        if let baselineSwapMB,
           swapUsedMB - baselineSwapMB >= swapDeltaLimitMB { return true }
        // A failed sample reports zero; never treat "unknown" as critical.
        if systemFreeMB > 0, systemFreeMB < systemFreeLimitMB { return true }
        return false
    }
}

```

### `.omp/tools/hdr-idle-watchdog.sh`

```bash
#!/bin/bash
# Controlled HDR-idle watchdog. Run only during the Stage 0 memory experiment.
# Usage: .omp/tools/hdr-idle-watchdog.sh <PS5Stream PID> [WindowServer PID]
#
# Sampling is intentionally split:
#   - every 2 s: ps RSS + vm.swapusage only (cheap, does not suspend the target)
#   - every 30 s: footprint of PS5Stream
#   - on red line: one vmmap -summary, heartbeat snapshot, then kill -9
set -u

PS5_PID="${1:-}"
if [ -z "$PS5_PID" ] || ! kill -0 "$PS5_PID" 2>/dev/null; then
    echo "usage: $0 <live PS5Stream PID> [WindowServer PID]" >&2
    exit 2
fi

WS_PID="${2:-$(pgrep -x WindowServer | head -1)}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="$HOME/Library/Logs/ps5stream-watchdog-$STAMP.log"
INCIDENT="$HOME/Library/Logs/ps5stream-incident-$STAMP.log"
APP_LIMIT_MB=1536
WS_DELTA_LIMIT_MB=1536
SWAP_DELTA_LIMIT_MB=2048

rss_mb() {
    local pid="$1" value
    value="$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ')"
    if [ -n "$value" ]; then
        echo $((value / 1024))
    else
        echo 0
    fi
}

swap_used_mb() {
    local value
    value="$(sysctl -n vm.swapusage 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "used") { print $(i + 2); exit }}' | tr -d 'M')"
    case "$value" in
        ''|*[!0-9.]*) echo 0 ;;
        *) echo "${value%.*}" ;;
    esac
}

capture_incident() {
    local reason="$1" app="$2" ws="$3" swap="$4"
    {
        echo "=== $(date) ==="
        echo "reason: $reason"
        echo "PS5 pid=$PS5_PID rss=${app}MB; WindowServer pid=${WS_PID:-none} rss=${ws}MB; swap=${swap}MB"
        echo "--- vmmap PS5Stream ---"
        vmmap -summary "$PS5_PID" 2>&1 || true
        if [ -n "$WS_PID" ]; then
            echo "--- vmmap WindowServer (sudo -n) ---"
            sudo -n vmmap -summary "$WS_PID" 2>&1 || echo "sudo -n unavailable"
        fi
        echo "--- heartbeat ---"
        cat /tmp/ps5stream.heartbeat 2>/dev/null || true
        echo
    } >> "$INCIDENT"
}

APP0="$(rss_mb "$PS5_PID")"
WS0=0
[ -n "$WS_PID" ] && WS0="$(rss_mb "$WS_PID")"
SWAP0="$(swap_used_mb)"
LAST_FOOTPRINT=0

{
    echo "start $(date)"
    echo "PS5 pid=$PS5_PID baseline=${APP0}MB"
    echo "WindowServer pid=${WS_PID:-none} baseline=${WS0}MB"
    echo "swap baseline=${SWAP0}MB"
} | tee "$LOG"

while kill -0 "$PS5_PID" 2>/dev/null; do
    APP="$(rss_mb "$PS5_PID")"
    WS=0
    [ -n "$WS_PID" ] && WS="$(rss_mb "$WS_PID")"
    SWAP="$(swap_used_mb)"
    NOW="$(date +%H:%M:%S)"
    echo "$NOW app=${APP}MB ws=${WS}MB swap=${SWAP}MB" >> "$LOG"

    REASON=""
    [ "$APP" -ge $((APP0 + APP_LIMIT_MB)) ] && REASON="PS5Stream RSS +${APP_LIMIT_MB}MB"
    [ -n "$WS_PID" ] && [ "$WS" -ge $((WS0 + WS_DELTA_LIMIT_MB)) ] && REASON="WindowServer RSS +${WS_DELTA_LIMIT_MB}MB"
    [ "$SWAP" -ge $((SWAP0 + SWAP_DELTA_LIMIT_MB)) ] && REASON="swap +${SWAP_DELTA_LIMIT_MB}MB"

    if [ -n "$REASON" ]; then
        echo "RED LINE: $REASON" | tee -a "$LOG"
        capture_incident "$REASON" "$APP" "$WS" "$SWAP"
        kill -9 "$PS5_PID" 2>/dev/null || true
        echo "killed $PS5_PID; incident=$INCIDENT" | tee -a "$LOG"
        exit 0
    fi

    if [ $((SECONDS - LAST_FOOTPRINT)) -ge 30 ]; then
        LAST_FOOTPRINT=$SECONDS
        if command -v footprint >/dev/null 2>&1; then
            echo "--- footprint ---" >> "$LOG"
            footprint -p "$PS5_PID" >> "$LOG" 2>&1 || true
        fi
    fi

    sleep 2
done

echo "PS5Stream $PS5_PID exited; log=$LOG" | tee -a "$LOG"

```

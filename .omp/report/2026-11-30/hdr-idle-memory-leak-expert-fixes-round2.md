# HDR idle 内存事故：专家意见落地（Round 2）

日期：2026-11-30  
范围：根据专家对 `hdr-idle-memory-leak-audit-expert-sync.md` 的 4 点审计意见，修改 `Renderer` 的循环、暂停、内存熔断和 present 限流。  
状态：代码已修改并通过本地构建/单测；**尚未再次跑 HDR 实机**。

## 1. 本轮结论

专家指出的 4 个问题已落到代码：

1. `startRenderLoop`、`startPreRenderLoop`、`startPresentLoop` 以及内层 `presentReadyLoop` 的每次迭代都包在 `autoreleasepool` 中，避免 GCD 工作线程因 `while true` 永不返回而累积 Objective-C/Metal/CoreVideo autoreleased 对象。
2. `renderingPaused` 状态机：窗口不可见、屏幕睡眠、登录会话 inactive 时，暂停 display link、pre-render、present，并丢弃新解码帧；网络/解码仍保持，避免 PS5 会话断开。
3. `MemoryGuard` 已从 `record()`（GPU completion 回调链）迁移到独立的 `heartbeatTimer`，并新增 `DispatchSource.makeMemoryPressureSource(.critical)`；触发后停止渲染、清空队列、flush texture cache、关闭 EDR、停止串流并退出进程。
4. `presentInFlight` 检查前移到 `nextDrawable()` 之前；`preRenderInFlight` 收紧到 2，`presentInFlight` 收紧到 3；heartbeat 的 in-flight 读取移入锁内。

当前 `build/PS5Stream.app` 为 build 41，`/private/tmp` 已清理到 24K；本轮没有提交 commit。

## 2. 修改细节

### 2.1 autoreleasepool

三个 GCD 工作循环现在是：

```swift
while true {
    var stop = false
    autoreleasepool {
        guard let self else { stop = true; return }
        ...
    }
    if stop { return }
}
```

`presentReadyLoop()` 内部也按每次 present 迭代包 `autoreleasepool`。这样 `nextDrawable()`、`makeCommandBuffer()`、render pass/encoder、CoreVideo 桥接对象会在每帧结束后排空，而不是等线程退出。

### 2.2 不可见/息屏暂停

新增状态：

```swift
private var screenAsleep = false
private var sessionInactive = false
private var renderingPaused = false
```

监听：

- `NSWindow.didChangeOcclusionStateNotification`
- `NSWorkspace.screensDidSleepNotification`
- `NSWorkspace.screensDidWakeNotification`
- `NSWorkspace.sessionDidResignActiveNotification`
- `NSWorkspace.sessionDidBecomeActiveNotification`

`updatePauseState()` 在以下条件暂停：

```swift
let paused = !viewVisible || screenAsleep || sessionInactive
```

暂停时：

- `displayLink.isPaused = true`
- `pending.removeAll()`，`enqueue()` 直接丢弃新解码帧
- pre-render / present 循环不取帧、不调用 `nextDrawable()`
- `CVMetalTextureCacheFlush(textureCache, 0)`

恢复时重新唤醒三个工作循环。网络/chiaki 收包与解码仍运行，因此不会因为暂停而丢会话。

### 2.3 MemoryGuard 迁移

`record()` 中的旧检查已删除；现在心跳每秒独立采样：

```swift
let sample = heartbeatSampler.sample()
if baselineSwapMB == 0 { baselineSwapMB = sample.swapUsedMB }
if !memoryGuardTripped,
   MemoryGuard.shouldStop(ownMB: sample.memoryMB,
                          systemFreeMB: sample.systemFreeMB,
                          swapUsedMB: sample.swapUsedMB,
                          baselineSwapMB: baselineSwapMB) {
    triggerMemoryEmergency("heartbeat", sample: sample)
}
```

阈值：

| 条件 | 新值 |
|---|---:|
| app `phys_footprint` | ≥ 1,200 MB |
| swap 相对启动基线增量 | ≥ 2,048 MB |
| swap 绝对值 | ≥ 6,144 MB |
| system free | < 256 MB |
| 内核 `DispatchSourceMemoryPressure(.critical)` | 立即触发 |

`triggerMemoryEmergency` 不依赖 GPU completion：

- 设置 `renderStop = true`
- 清空 `pending` / `ready`
- `CVMetalTextureCacheFlush`
- `metalLayer.wantsExtendedDynamicRangeContent = false`
- 停止串流
- 0.5s 后 `NSApp.terminate(nil)`，让 WindowServer 释放该进程的全部 IOSurface/EDR 层

### 2.4 present 限流

- `preRenderInFlight` 上限从 4 改为 **2**。
- `presentInFlight` 上限从 4 改为 **3**。
- `presentReadyLoop` 和 `renderFromDisplayLink` 都在 `nextDrawable()` **之前**检查 `presentInFlight < 3`；容量不足时把 `readyFrame` 放回队首，不再先拿一个 ~85MB 的 drawable 再丢弃。
- `presentReady()` 入口的旧上限检查已删除，避免二次丢弃已经取得的 drawable。
- `heartbeat` 在锁内复制 `preInFlight` / `presentInFlightNow`，不再锁外读并发 Int。

## 3. 验证

- `swift build`：通过。
- `swift test --filter FramePlanningTests`：17 tests / 4 suites 全部通过。
- `git diff --check`：通过。
- `Tools/make-app.sh`：`build/PS5Stream.app` build 41。
- 本地 `--file` smoke：日志出现 `render: paused (visible false, ...)` 后 `render: resumed`，进程 exit 0。
- `/private/tmp`：24K；无 `ps5stream-*` 残留。
- **未跑真实 HDR idle**；需要外部 watchdog 兜底后再做场景 A/B。

## 4. 请专家判断

1. **autoreleasepool 的位置是否足够？**  
   三个 `while true` 的每次迭代已包池；`presentReadyLoop()` 内部也包。是否还需要在 `preRender()`/`presentReady()` 内部单独包一层，或者当前粒度已经足够？`DispatchQueue.asyncAfter` 的 pacer hold 回调是否也需要显式池？

2. **暂停策略是否过于激进？**  
   当前 `!viewVisible` 就暂停；macOS 可能在窗口仍可见时短暂报告 `visible=false`（旧代码注释曾这样警告）。专家建议的“不可见/息屏暂停”是否应按 `lowLatency || HDR` 限定，还是所有模式都暂停？窗口被其他 app 完全遮挡但用户仍在听声音时，停渲染是否可接受？

3. **退出进程是否是正确止损？**  
   当前 MemoryGuard 先 `client.stop()`，0.5s 后 `NSApp.terminate(nil)`。是否应该直接 `exit(70)`/`kill` 自己以避免 AppKit 终止流程卡住？0.5s 是否足够让 `metalLayer.wantsExtendedDynamicRangeContent = false` 生效？

4. **阈值和采样是否还会误杀？**  
   own 1,200 MB、swap delta 2,048 MB、swap 绝对 6,144 MB、free 256 MB、kernel `.critical`。正常 HDR 运行约 500–600 MB；这个组合是否合理？`baselineSwapMB` 只在第一次 heartbeat 采样，若启动时已有其他进程 swap，基线会包含它们；是否需要改用 `vm.swapusage` 的滚动最小值？

5. **presentInFlight 的时序是否还有窗口？**  
   检查在 `nextDrawable()` 前，递增在 `cb.present()` 后、`cb.commit()` 前；如果两个 present 线程/回调交错，`presentInFlight` 是否会短暂超过 3？是否应把递增提前到 `nextDrawable()` 前、并在所有失败路径（尺寸不匹配、makeCommandBuffer、encoder 失败、nextDrawable 返回 nil）显式递减？

6. **外部 watchdog 的最小实现**  
   专家建议外部 shell 每 2 秒检查 `PS5Stream` / `WindowServer` footprint、`vm.swapusage`，超线 `kill -9`，并在告警前抓 `vmmap -summary`。这个脚本是否应放进 `Tools/` 并在报告中作为实验前置条件？是否有更合适的 `footprint`/`vmmap` 采样频率，避免采样本身影响结果？

## 5. 当前判断边界

- 代码层已按专家意见封堵：循环 autorelease、不可见/息屏暂停、独立 heartbeat 熔断、drawable 前限流。
- 200GB 的唯一根因仍未实证；下一步应在外部 watchdog 下跑场景 A（亮屏 HDR idle 3 分钟）与场景 B（HDR 低延迟 + 遮挡/息屏 60 秒），对比 `PS5Stream` 与 `WindowServer` 的 `vmmap -summary`。
- 在场景 B 复现前，不应再调整 HDR 峰值亮度、色调映射或低延迟画质参数。

## 附录 A：当前工作区完整 `git diff`

基准：`git diff -- Sources/PS5Stream`。包含上一轮 cache/temp 修改与本轮循环/暂停/MemoryGuard 修改；新增文件不在 `git diff` 中，见附录 B。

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
index 277c5e8..08e6360 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -107,6 +107,10 @@ final class RenderView: NSView {
     private var activity: NSObjectProtocol?
     private var occlusionObserver: NSObjectProtocol?
     private var viewVisible = true
+    private var workspaceObservers: [NSObjectProtocol] = []
+    private var screenAsleep = false
+    private var sessionInactive = false
+    private var renderingPaused = false
     private var presentLock = NSLock()
     private lazy var renderQueue = DispatchQueue(label: "ps5stream.render", qos: .userInteractive)
     private let renderWake = DispatchSemaphore(value: 0)
@@ -165,6 +169,9 @@ final class RenderView: NSView {
     private var latencySamples: [Double] = []
     private var hudFrameTimes: [Double] = []
     private let performanceSampler = PerformanceSampler()
+    private let heartbeatSampler = PerformanceSampler()
+    private var baselineSwapMB: Double = 0
+    private var memoryPressureSource: DispatchSourceMemoryPressure?
 
     private let telemetryQueue = DispatchQueue(label: "ps5stream.telemetry", qos: .userInitiated)
     private let heartbeatQueue = DispatchQueue(label: "ps5stream.heartbeat", qos: .utility)
@@ -194,16 +201,23 @@ final class RenderView: NSView {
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
 
@@ -248,7 +262,10 @@ final class RenderView: NSView {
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
@@ -287,6 +304,14 @@ final class RenderView: NSView {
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
@@ -300,8 +325,13 @@ final class RenderView: NSView {
 
     deinit {
         heartbeatTimer?.cancel()
+        try? FileManager.default.removeItem(at: TempArtifacts.heartbeatURL)
         displayLink?.invalidate()
+        memoryPressureSource?.cancel()
+        memoryPressureSource = nil
         if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
+        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
+        workspaceObservers.removeAll()
         if let activity { ProcessInfo.processInfo.endActivity(activity) }
         lock.lock()
         renderStop = true
@@ -345,68 +375,76 @@ final class RenderView: NSView {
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
@@ -415,74 +453,100 @@ final class RenderView: NSView {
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
-                lock.unlock()
-                let delay = max(0, until - now)
-                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) { [weak self] in
-                    self?.presentWake.signal()
+            var finished = false
+            autoreleasepool {
+                lock.lock()
+                guard lowLatency, !renderingPaused, !ready.isEmpty else {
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
-                presentLock.unlock()
-                releaseSlot(readyFrame.slot)
+                var readyFrame = ready.removeFirst()
+                let now = CACurrentMediaTime()
+                switch lowLatencyPacer.decide(now: now) {
+                case .hold(let until):
+                    ready.insert(readyFrame, at: 0)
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
+                lock.unlock()
+                readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
+                readyPool.markBorrowedByPresent(readyFrame.slot)
+                readyFrame.frame.emittedAt = now
+                readyFrame.frame.trace.markTick(now)
+                readyFrame.frame.trace.markTarget(now)
+                readyFrame.frame.trace.markDrawableRequested(now)
+                // Check the cap before acquiring a drawable. A drawable is ~85 MB at 4K HDR; it
+                // must never be allocated only to be discarded because the pipeline is full.
                 lock.lock()
-                noDrawable += 1
-                dropped += 1
-                let retry = lowLatency && (!ready.isEmpty || !pending.isEmpty)
+                guard presentInFlight < 3 else {
+                    lock.unlock()
+                    ready.insert(readyFrame, at: 0)
+                    finished = true
+                    return
+                }
                 lock.unlock()
-                if retry {
-                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.002) { [weak self] in
-                        self?.presentWake.signal()
+                presentLock.lock()
+                guard let drawable = metalLayer.nextDrawable() else {
+                    presentLock.unlock()
+                    releaseSlot(readyFrame.slot)
+                    lock.lock()
+                    noDrawable += 1
+                    dropped += 1
+                    let retry = lowLatency && (!ready.isEmpty || !pending.isEmpty)
+                    lock.unlock()
+                    if retry {
+                        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.002) { [weak self] in
+                            self?.presentWake.signal()
+                        }
                     }
+                    finished = true
+                    return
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
+                readyFrame.frame.trace.markDrawableAcquired(CACurrentMediaTime())
+                let rendered = presentReady(readyFrame, drawable: drawable)
+                presentLock.unlock()
+                lock.lock()
+                if rendered {
+                    lowLatencyPacer.noteCommitted(CACurrentMediaTime())
+                } else {
+                    dropped += 1
+                }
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
@@ -541,7 +605,7 @@ final class RenderView: NSView {
     private func renderFromDisplayLink(tickAt: CFTimeInterval, targetAt: CFTimeInterval,
                                        duration: CFTimeInterval) {
         lock.lock()
-        guard !renderStop, cachedHasWindow else { lock.unlock(); return }
+        guard !renderStop, !renderingPaused, cachedHasWindow else { lock.unlock(); return }
         guard !lowLatency else { lock.unlock(); return }
         // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
         // Pacing reads only the display link's target clock: the present blit after the fact can
@@ -570,6 +634,13 @@ final class RenderView: NSView {
         readyFrame.frame.trace.markTick(tickAt)
         readyFrame.frame.trace.markTarget(targetAt)
         readyFrame.frame.trace.markDrawableRequested(CACurrentMediaTime())
+        lock.lock()
+        guard presentInFlight < 3 else {
+            lock.unlock()
+            ready.insert(readyFrame, at: 0)
+            return
+        }
+        lock.unlock()
         presentLock.lock()
         guard let drawable = metalLayer.nextDrawable() else {
             presentLock.unlock()
@@ -642,6 +713,8 @@ final class RenderView: NSView {
         super.viewDidMoveToWindow()
         cacheGeometry()
         fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
+        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
+        workspaceObservers.removeAll()
         if let occlusionObserver {
             NotificationCenter.default.removeObserver(occlusionObserver)
             self.occlusionObserver = nil
@@ -667,12 +740,57 @@ final class RenderView: NSView {
             self?.lock.lock()
             self?.viewVisible = window.occlusionState.contains(.visible)
             self?.lock.unlock()
+            self?.updatePauseState()
         }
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
+        }
+        updatePauseState()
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
+        let paused = !viewVisible || screenAsleep || sessionInactive
+        let changed = paused != renderingPaused
+        renderingPaused = paused
+        if paused { pending.removeAll(keepingCapacity: true) }
+        lock.unlock()
+        guard changed else { return }
+        displayLink?.isPaused = paused
+        if paused {
+            CVMetalTextureCacheFlush(textureCache, 0)
+            print("render: paused (visible \(viewVisible), screen asleep \(screenAsleep), session inactive \(sessionInactive))")
+        } else {
+            print("render: resumed")
+            renderWake.signal()
+            preRenderWake.signal()
+            presentWake.signal()
+        }
     }
 
     private func preferredFrameRateRange() -> CAFrameRateRange {
@@ -709,6 +827,7 @@ final class RenderView: NSView {
         let now = CACurrentMediaTime()
         trace.markEnqueued(now)
         lock.lock()
+        if renderingPaused { lock.unlock(); return }
         lastWatchdogDecodeAt = decodeAt
         lastWatchdogEmitAt = now
         if frameGapSince > 0 {
@@ -768,6 +887,7 @@ final class RenderView: NSView {
         let readyCount = ready.count
         let available = readyPool.available
         let low = lowLatency
+        let hdr = hdrActive
         let lastRecord = lastStats
         let visible = viewVisible
         let noDrawableNow = noDrawable
@@ -784,6 +904,8 @@ final class RenderView: NSView {
             lastPresentProgressAt = now
             watchdogWakes += 1
         }
+        let preInFlight = preRenderInFlight
+        let presentInFlightNow = presentInFlight
         lock.unlock()
         if stalled {
             Stage0Trace.shared.event(String(format: "watchdog forced wake ready %d avail %d pending %d cb %d/%d",
@@ -800,16 +922,26 @@ final class RenderView: NSView {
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
+        if baselineSwapMB == 0 { baselineSwapMB = sample.swapUsedMB }
+        if !memoryGuardTripped,
+           MemoryGuard.shouldStop(ownMB: sample.memoryMB,
+                                  systemFreeMB: sample.systemFreeMB,
+                                  swapUsedMB: sample.swapUsedMB,
+                                  baselineSwapMB: baselineSwapMB) {
+            triggerMemoryEmergency("heartbeat", sample: sample)
+        }
     }
 
     // MARK: - Frame description
@@ -906,6 +1038,11 @@ final class RenderView: NSView {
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
@@ -1018,10 +1155,12 @@ final class RenderView: NSView {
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
@@ -1029,6 +1168,7 @@ final class RenderView: NSView {
             }
         }
         lock.lock()
+        preRenderInFlight += 1
         cbCommitted += 1
         lock.unlock()
         readyPool.markInFlightPreRender(slot)
@@ -1121,6 +1261,7 @@ final class RenderView: NSView {
                 self.lock.lock()
                 self.lastCBStatus = String(describing: cb.status)
                 self.cbCompleted += 1
+                self.presentInFlight = max(0, self.presentInFlight - 1)
                 if cb.status != .completed { self.cbStatusErrors += 1 }
                 self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
                 self.lock.unlock()
@@ -1130,6 +1271,7 @@ final class RenderView: NSView {
         cb.present(drawable)
         frame.trace.markPresentCommitted(CACurrentMediaTime())
         lock.lock()
+        presentInFlight += 1
         cbCommitted += 1
         lastPresentProgressAt = CACurrentMediaTime()
         lock.unlock()
@@ -1142,6 +1284,11 @@ final class RenderView: NSView {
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
@@ -1152,6 +1299,30 @@ final class RenderView: NSView {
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
+    }
+
     private func percentilePair(_ values: [Double]) -> String {
         guard !values.isEmpty else { return "—" }
         let sorted = values.sorted()
@@ -1225,6 +1396,8 @@ final class RenderView: NSView {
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
import Foundation

/// Last-resort protection for an unattended HDR stream. Native compositor/texture caches are
/// outside the app's allocation accounting, so watch both the process footprint and the system
/// pressure that precedes a WindowServer watchdog kill.
enum MemoryGuard {
    static let ownLimitMB: Double = 1_200
    static let systemFreeLimitMB: Double = 256
    static let swapDeltaLimitMB: Double = 2_048
    static let swapAbsoluteLimitMB: Double = 6_144

    static func shouldStop(ownMB: Double, systemFreeMB: Double, swapUsedMB: Double,
                           baselineSwapMB: Double) -> Bool {
        if ownMB >= ownLimitMB { return true }
        if swapUsedMB >= swapAbsoluteLimitMB { return true }
        if baselineSwapMB > 0, swapUsedMB - baselineSwapMB >= swapDeltaLimitMB { return true }
        // A failed sample reports zero; never treat "unknown" as critical.
        if systemFreeMB > 0, systemFreeMB < systemFreeLimitMB { return true }
        return false
    }
}

```

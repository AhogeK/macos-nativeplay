# HDR 内存事故：最终代码 Review（30 分钟后台 HDR 验证后）

日期：2026-11-30  
范围：`/Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay` 当前工作区未提交代码  
状态：代码已通过构建/单测；已完成 30 分钟 Mi 屏后台 HDR 验证；**尚未提交，等待专家 Review**。  
作者说明：专家无法访问仓库，本文件包含当前完整 `git diff`、新增源码全文和 watchdog 全文。

## 1. 结论先行

这轮最关键的验证是：**HDR 在后台持续渲染约 30 分钟，没有复现内存暴涨，也没有触发 watchdog 红线。**

- 06:06:18–06:36:30：连续出帧 **110,507 帧 / 221,608 ticks**，约 30 分钟。
- 06:36:30–06:38:06：短暂 `render: paused` 96 秒，随后 `render: resumed`。
- 06:38:06–06:39:36：继续正常出帧，之后主动关闭。
- PS5Stream footprint：**240–252 MB，峰值 257 MB**。
- PS5Stream RSS：**101–103 MB**。
- WindowServer `top MEM`：**1568–2106 MB**，最后 2106 MB；没有持续增长。
- Swap：全程 **9 MB**。
- Compressor：**4165 → 4067 MB**，没有增长。
- `no_drawable 0`、`lost 0`、`decode errors 0`，没有 `RED LINE`，没有 incident 文件。

因此本轮可以判定：**后台 HDR 渲染 30 分钟没有复现上次的 200GB+/WindowServer 爆炸**。  
但它不是最终结论：只在 Mi 屏 3440×1440 跑了 30 分钟，没有在 XDR 4112×2580 上跑长时间，也没有覆盖显示器睡眠/锁屏/Wake 等路径。

## 2. 这次到底改了什么

当前工作区包含 7 个已跟踪文件修改 + 2 个新增源码 + 1 个新增脚本：

| 文件 | 作用 |
|---|---|
| `Sources/PS5Stream/Renderer.swift` | HDR 10-bit、EDR、暂停/遮挡、present 预留、低延迟、内存遥测、纹理缓存 |
| `Sources/PS5Stream/MemoryGuard.swift`（新增） | 进程/系统内存读取、swap 增长、critical pressure、12GB 绝对阈值、紧急退出 |
| `Sources/PS5Stream/PerformanceSampler.swift` | HUD 的 MEM/SYS/SWAP 采样 |
| `Sources/PS5Stream/TempArtifacts.swift`（新增） | `/tmp` stall/dump/heartbeat 清理与数量上限 |
| `Sources/PS5Stream/FrameDump.swift` | 使用 `TempArtifacts` |
| `Sources/PS5Stream/Stage0Trace.swift` | 使用 `TempArtifacts` |
| `Sources/PS5Stream/HUDView.swift` | 内存与 HDR 字段 |
| `Sources/PS5Stream/Microphone.swift` | 音频输入边界 |
| `Sources/PS5Stream/main.swift` | HDR 选项、测试开关 |
| `.omp/tools/hdr-idle-watchdog.sh`（新增） | 独立 watchdog：RSS/swap/compressor/top/footprint，红线 kill |

前一轮已提交、当前不在 diff 中的基础：

- `0d366d9`：Stage 1 HDR10 passthrough（10-bit `x420` + PQ EDR）。
- `3188477`：音频设备变化加固。
- 当前 `main` 比 `origin/main` 多一个本地 cleanup commit `b7a4d18`（未推送）。

## 3. 验证环境与命令

```bash
cd /Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay

open -n build/PS5Stream.app --args \
  --host 192.168.5.224 \
  --hdr \
  --test-overlay 1 \
  --verbose
```

- `--test-overlay 1`：Mi Monitor，`3440×1440`，非 XDR。
- 日志确认：`decoder: first frame ... format 'x420' ... SMPTE_ST_2084_PQ ... ITU_R_2020`；`render: HDR EDR on`。
- 低延迟模式，60 fps；`--test-overlay` 让画面保持在 Mi 上可见，同时在 XDR 上做别的事。
- watchdog 由用户启动：

```bash
PID=$(pgrep -x PS5Stream | head -1)
.omp/tools/hdr-idle-watchdog.sh "$PID" > /tmp/ps5-watchdog.out 2>&1 &
```

日志保留：`~/Library/Logs/ps5stream-watchdog-20261130-060618.log`。

## 4. 关键日志

HDR 启动：

```text
render: drawable 3440×1440 (view 3440×1440 @1.0x)
window: test overlay 1 on Mi Monitor
decoder: first frame 1920x1080 format 'x420' transfer SMPTE_ST_2084_PQ primaries ITU_R_2020 matrix ITU_R_2020 mastering false contentLight false
render: HDR EDR on (PQ/Rec.2020, content max 1000 nits)
```

30 分钟时的 heartbeat（暂停前）：

```text
heartbeat: record age 93.5 s, decode age 93.2 s, emit age 93.2 s,
link ticks 221608, taken 110507, pending 0, ready 0, avail 2,
low yes, hdr yes, inFlight 0/0, visible no,
cb c/e/x 221014/221014/0, present cb/fb 110507/114,
throttle/pending 0/0, fail d/t/c/e 0/0/0/0, no_drawable 0,
pacerHold no, pacerAgeMs 93186.9, cbState MTLCommandBufferStatus(rawValue: 4)/none
```

暂停/恢复：

```text
render: paused (visible false, screen asleep false, session inactive false)
...
render: resumed
06:38:06 native 1080p60 HDR10 · Catmull-Rom | 1920x1080 -> 3440x1440 | in 0 fps, shown 0 fps ...
```

注意：`visible no` 期间 `taken` 仍在增长，说明这轮确实测试了后台 HDR 渲染，而不是暂停态。06:36:30 的暂停只持续 96 秒，随后恢复。

## 5. 代码 Review 重点

### 5.1 暂停/恢复与 ready slot

`Renderer.updatePauseState()` 在 `paused` 时清空 `pending`、把 `ready` 摘到锁外释放 slot，并 `CVMetalTextureCacheFlush`。  
之前专家确认：单 `MTLCommandQueue` + 非 Heap 纹理下，GPU 仍可能持有纹理引用但不会写；真正风险是 slot 被复用后 GPU 还在读。

当前实现：

- `releaseSlot` 只把 slot 还给 `ReadyTexturePool`，并 `preRenderWake.signal()`。
- `pause` 时 `preRenderInFlight` **没有等待归零**；这是当前最需要专家确认的边界。
- 如果 pre-render command buffer 仍在读 ready 纹理，而 `pause` 立即把 slot 还给池，下一帧重新 borrow 可能覆盖同一纹理。

### 5.2 present 预留

- `renderFromDisplayLink()`：在锁内检查 `!ready.isEmpty && presentInFlight < 3`，移除 ready，`presentInFlight += 1`。
- `presentReadyLoop()`：同样在锁内检查并预留。
- `presentReady()` 内部不再递增；所有 pre-commit 失败路径调用 `finishPresentReservation()`。
- `presentReady()` 的 completion 和早退都只减一次；需要专家确认没有遗漏路径。

### 5.3 MemoryGuard

- baseline：启动后第一次采样记录 `swapUsedMB`；之后 rolling `min`。
- `swapDeltaLimitMB = 2048`；`swapAbsoluteLimitMB = 12288` 且要求 `delta >= 512MB`。
- critical memory pressure source：启动时注册，触发 `checkMemoryPressure()`。
- 紧急退出：主线程 0.5s `NSApp.terminate`，全局 1.5s `fflush` + `_exit(70)` 硬兜底。
- 风险：`NSApp.terminate` 可能被 AppKit 的 sheet/对话框拖住，所以硬退出存在；但会无机会写完整日志。

### 5.4 watchdog 的盲区

`.omp/tools/hdr-idle-watchdog.sh` 红线：

- `PS5Stream RSS +1536MB`
- `WindowServer RSS +1536MB`
- `swap +2048MB`
- `compressor +4096MB`

但 `ps RSS` 和 `footprint` 差距很大：这轮 app RSS 只有 101–103MB，而 footprint 240–252MB；WindowServer RSS 699–704MB，而 `top MEM` 1568–2106MB。  
`top`/`footprint` 只记录，不参与红线，所以如果泄漏只体现在 WindowServer `top MEM`，watchdog 可能等到 compressor/swap 才触发。专家需要判断是否应把 `top MEM` 或 footprint 纳入阈值。

### 5.5 测试开关

新增：

```swift
private let ignoresOcclusion =
    ProcessInfo.processInfo.environment["PS5STREAM_IGNORE_OCCLUSION"] == "1"
```

作用：`updatePauseState()` 中 `(occlusionPaused && !ignoresOcclusion) || ...`，仅绕过 occlusion，不绕过 screen sleep/session。  
这是 test-only 开关；提交前是否保留、是否改为 CLI 参数、是否加 `#if DEBUG`，请专家判断。

## 6. 请专家回答

1. **30 分钟后台 HDR 无增长，是否足以作为提交前的阻塞条件通过？** 还是必须在 XDR 上再跑 1 小时以上？
2. **`updatePauseState()` 在 `preRenderInFlight` 未归零时释放 ready slot 是否安全？** 当前单 `MTLCommandQueue` + 非 Heap 纹理；如果不安全，最小修复是等待 in-flight 还是延迟到 completion 再归还？
3. **`presentInFlight` 预留/释放是否有遗漏路径？** 请重点看 `presentReadyLoop`、`presentReady`、`finishPresentReservation` 和 `renderFromDisplayLink`。
4. **`PS5STREAM_IGNORE_OCCLUSION` 是否应保留？** 它只用于复现，不应影响正式用户路径。
5. **watchdog 是否应把 `top MEM`/`footprint` 纳入红线？** 目前 RSS 明显低估，可能晚触发。
6. **MemoryGuard 的 12GB 绝对阈值 + 512MB 净增 + 1.5s `_exit(70)` 是否合理？**
7. **`CVMetalTextureCache` 的 `maximumTextureAge = 0.5` 和 pause 时 `CVMetalTextureCacheFlush` 是否足够？** 是否还存在 hidden/EDR drawable 保留路径？
8. **提交范围**：当前工作区包含内存修复、HDR 收尾、测试 hook、watchdog；建议拆成几个 commit？是否把 `.omp/tools/hdr-idle-watchdog.sh` 和测试 hook 一起提交？

## 7. 验证结果

- `swift build`：通过
- `swift test --filter FramePlanningTests`：17 tests / 4 suites 通过
- `bash -n .omp/tools/hdr-idle-watchdog.sh`：通过
- `git diff --check`：通过
- `Tools/make-app.sh`：`build/PS5Stream.app` build 41
- 30 分钟后台 HDR：无红线、无 incident、内存平稳
- 未测试：XDR 长跑、显示器睡眠/锁屏、完全隐藏窗口（当前会停 CADisplayLink）

## 8. 当前 Git 状态

```text
 M Sources/PS5Stream/FrameDump.swift
 M Sources/PS5Stream/HUDView.swift
 M Sources/PS5Stream/Microphone.swift
 M Sources/PS5Stream/PerformanceSampler.swift
 M Sources/PS5Stream/Renderer.swift
 M Sources/PS5Stream/Stage0Trace.swift
 M Sources/PS5Stream/main.swift
?? Sources/PS5Stream/MemoryGuard.swift
?? Sources/PS5Stream/TempArtifacts.swift
?? .omp/tools/hdr-idle-watchdog.sh
```

未提交。等专家 Review 通过后再决定 commit 拆分与提交。

## 附录 A：当前完整 `git diff`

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
index 277c5e8..db72c50 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -11,6 +11,7 @@ import FramePlanning
 import Metal
 import QuartzCore
 import simd
+import Darwin
 
 private let shaderSource = """
 #include <metal_stdlib>
@@ -107,6 +108,15 @@ final class RenderView: NSView {
     private var activity: NSObjectProtocol?
     private var occlusionObserver: NSObjectProtocol?
     private var viewVisible = true
+    private var workspaceObservers: [NSObjectProtocol] = []
+    private var screenAsleep = false
+    private var sessionInactive = false
+    private var renderingPaused = false
+    private var occlusionPaused = false
+    /// Test-only: keep rendering while the window is occluded/backgrounded.
+    private let ignoresOcclusion =
+        ProcessInfo.processInfo.environment["PS5STREAM_IGNORE_OCCLUSION"] == "1"
+    private var occlusionPauseWork: DispatchWorkItem?
     private var presentLock = NSLock()
     private lazy var renderQueue = DispatchQueue(label: "ps5stream.render", qos: .userInteractive)
     private let renderWake = DispatchSemaphore(value: 0)
@@ -165,6 +175,9 @@ final class RenderView: NSView {
     private var latencySamples: [Double] = []
     private var hudFrameTimes: [Double] = []
     private let performanceSampler = PerformanceSampler()
+    private let heartbeatSampler = PerformanceSampler()
+    private var baselineSwapMB: Double?
+    private var memoryPressureSource: DispatchSourceMemoryPressure?
 
     private let telemetryQueue = DispatchQueue(label: "ps5stream.telemetry", qos: .userInitiated)
     private let heartbeatQueue = DispatchQueue(label: "ps5stream.heartbeat", qos: .utility)
@@ -194,16 +207,23 @@ final class RenderView: NSView {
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
 
@@ -248,11 +268,17 @@ final class RenderView: NSView {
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
         print("render: pixel format rgba16f")
+        if ignoresOcclusion {
+            print("render: occlusion pause ignored (PS5STREAM_IGNORE_OCCLUSION=1)")
+        }
         metalLayer.framebufferOnly = true
         metalLayer.isOpaque = true
         metalLayer.contentsGravity = .resize
@@ -287,6 +313,14 @@ final class RenderView: NSView {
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
@@ -300,8 +334,15 @@ final class RenderView: NSView {
 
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
@@ -345,68 +386,76 @@ final class RenderView: NSView {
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
@@ -415,74 +464,92 @@ final class RenderView: NSView {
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
+                    releaseSlot(readyFrame.slot)
+                    finishPresentReservation()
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
@@ -541,7 +608,7 @@ final class RenderView: NSView {
     private func renderFromDisplayLink(tickAt: CFTimeInterval, targetAt: CFTimeInterval,
                                        duration: CFTimeInterval) {
         lock.lock()
-        guard !renderStop, cachedHasWindow else { lock.unlock(); return }
+        guard !renderStop, !renderingPaused, cachedHasWindow else { lock.unlock(); return }
         guard !lowLatency else { lock.unlock(); return }
         // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
         // Pacing reads only the display link's target clock: the present blit after the fact can
@@ -561,7 +628,12 @@ final class RenderView: NSView {
             lock.unlock()
             return
         }
+        guard presentInFlight < 3 else {
+            lock.unlock()
+            return
+        }
         var readyFrame = ready.removeFirst()
+        presentInFlight += 1
         let backlogAfterPop = ready.count
         lock.unlock()
         readyFrame.frame.trace.markPresentTaken(CACurrentMediaTime())
@@ -574,6 +646,7 @@ final class RenderView: NSView {
         guard let drawable = metalLayer.nextDrawable() else {
             presentLock.unlock()
             releaseSlot(readyFrame.slot)
+            finishPresentReservation()
             lock.lock()
             noDrawable += 1
             lock.unlock()
@@ -642,6 +715,10 @@ final class RenderView: NSView {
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
@@ -660,19 +737,93 @@ final class RenderView: NSView {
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
+        let paused = (occlusionPaused && !ignoresOcclusion) || screenAsleep || sessionInactive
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
@@ -709,6 +860,7 @@ final class RenderView: NSView {
         let now = CACurrentMediaTime()
         trace.markEnqueued(now)
         lock.lock()
+        if renderingPaused { lock.unlock(); return }
         lastWatchdogDecodeAt = decodeAt
         lastWatchdogEmitAt = now
         if frameGapSince > 0 {
@@ -768,6 +920,7 @@ final class RenderView: NSView {
         let readyCount = ready.count
         let available = readyPool.available
         let low = lowLatency
+        let hdr = hdrActive
         let lastRecord = lastStats
         let visible = viewVisible
         let noDrawableNow = noDrawable
@@ -784,6 +937,8 @@ final class RenderView: NSView {
             lastPresentProgressAt = now
             watchdogWakes += 1
         }
+        let preInFlight = preRenderInFlight
+        let presentInFlightNow = presentInFlight
         lock.unlock()
         if stalled {
             Stage0Trace.shared.event(String(format: "watchdog forced wake ready %d avail %d pending %d cb %d/%d",
@@ -800,16 +955,30 @@ final class RenderView: NSView {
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
@@ -906,6 +1075,11 @@ final class RenderView: NSView {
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
@@ -1018,10 +1192,12 @@ final class RenderView: NSView {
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
@@ -1029,6 +1205,7 @@ final class RenderView: NSView {
             }
         }
         lock.lock()
+        preRenderInFlight += 1
         cbCommitted += 1
         lock.unlock()
         readyPool.markInFlightPreRender(slot)
@@ -1042,6 +1219,7 @@ final class RenderView: NSView {
         guard drawable.texture.width == ready.out.width,
               drawable.texture.height == ready.out.height else {
             releaseSlot(ready.slot)
+            finishPresentReservation()
             return false
         }
         guard let cb = queue.makeCommandBuffer() else {
@@ -1049,6 +1227,7 @@ final class RenderView: NSView {
             failCommandBuffer += 1
             lock.unlock()
             releaseSlot(ready.slot)
+            finishPresentReservation()
             return false
         }
         let pass = MTLRenderPassDescriptor()
@@ -1061,6 +1240,7 @@ final class RenderView: NSView {
             failEncoder += 1
             lock.unlock()
             releaseSlot(ready.slot)
+            finishPresentReservation()
             return false
         }
         encoder.setViewport(MTLViewport(
@@ -1121,9 +1301,12 @@ final class RenderView: NSView {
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
@@ -1136,12 +1319,25 @@ final class RenderView: NSView {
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
@@ -1152,6 +1348,35 @@ final class RenderView: NSView {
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
@@ -1225,6 +1450,8 @@ final class RenderView: NSView {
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

## 附录 B：新增源码与脚本全文

### `Sources/PS5Stream/MemoryGuard.swift`

```swift
enum MemoryGuard {
    static let ownLimitMB: Double = 1_200
    static let systemFreeLimitMB: Double = 256
    static let swapDeltaLimitMB: Double = 2_048
    static let swapAbsoluteLimitMB: Double = 12_288
    static let swapAbsoluteDeltaFloorMB: Double = 512

    static func shouldStop(ownMB: Double, systemFreeMB: Double, swapUsedMB: Double,
                           baselineSwapMB: Double?) -> Bool {
        if ownMB >= ownLimitMB { return true }
        if let baselineSwapMB {
            let delta = swapUsedMB - baselineSwapMB
            if delta >= swapDeltaLimitMB { return true }
            if swapUsedMB >= swapAbsoluteLimitMB, delta >= swapAbsoluteDeltaFloorMB { return true }
        }
        // A failed sample reports zero; never treat "unknown" as critical.
        if systemFreeMB > 0, systemFreeMB < systemFreeLimitMB { return true }
        return false
    }
}

```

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

### `.omp/tools/hdr-idle-watchdog.sh`

```bash
#!/bin/bash
# Controlled HDR-idle watchdog. Run only during the Stage 0 memory experiment.
# Usage: .omp/tools/hdr-idle-watchdog.sh <PS5Stream PID> [WindowServer PID]
#
# Sampling is intentionally split:
#   - every 2 s: ps RSS + vm.swapusage + compressor pages (cheap, no suspension)
#   - every 15 s: top MEM/CMPRS for PS5Stream and WindowServer (non-suspending)
#   - every 30 s: footprint for both processes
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
COMP_DELTA_LIMIT_MB=4096

sudo -n true 2>/dev/null && SUDO_OK=1 || SUDO_OK=0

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

compressor_mb() {
    vm_stat 2>/dev/null | awk '
        /page size of/ {
            for (i = 1; i <= NF; i++) if ($i == "of") { p = $(i + 1); gsub(/[^0-9]/, "", p) }
        }
        /Pages occupied by compressor/ {
            c = $NF; gsub(/[^0-9]/, "", c)
        }
        END {
            if (p == "" || c == "") print 0
            else printf "%.0f", c * p / 1048576
        }'
}

top_snapshot() {
    echo "--- top $(date +%H:%M:%S) ---"
    top -l 1 -stats pid,command,mem,cmprs -o mem -n 20 2>/dev/null \
        | grep -E 'PS5Stream|WindowServer' || true
}

capture_incident() {
    local reason="$1" app="$2" ws="$3" swap="$4" comp="$5"
    {
        echo "=== $(date) ==="
        echo "reason: $reason"
        echo "PS5 pid=$PS5_PID rss=${app}MB; WindowServer pid=${WS_PID:-none} rss=${ws}MB; swap=${swap}MB; compressor=${comp}MB"
        echo "--- vmmap PS5Stream ---"
        vmmap -summary "$PS5_PID" 2>&1 || true
        if [ -n "$WS_PID" ]; then
            echo "--- vmmap WindowServer (sudo -n) ---"
            sudo -n vmmap -summary "$WS_PID" 2>&1 || echo "sudo -n unavailable"
        fi
        echo "--- heartbeat ---"
        cat /tmp/ps5stream.heartbeat 2>/dev/null || true
        echo "--- top ---"
        top_snapshot
        echo
    } >> "$INCIDENT"
}

APP0="$(rss_mb "$PS5_PID")"
WS0=0
[ -n "$WS_PID" ] && WS0="$(rss_mb "$WS_PID")"
SWAP0="$(swap_used_mb)"
COMP0="$(compressor_mb)"
LAST_FOOTPRINT=0
LAST_TOP=0

{
    echo "start $(date)"
    echo "PS5 pid=$PS5_PID baseline=${APP0}MB"
    echo "WindowServer pid=${WS_PID:-none} baseline=${WS0}MB"
    echo "swap baseline=${SWAP0}MB"
    echo "compressor baseline=${COMP0}MB"
    echo "sudo -n available=$SUDO_OK"
} | tee "$LOG"

while kill -0 "$PS5_PID" 2>/dev/null; do
    APP="$(rss_mb "$PS5_PID")"
    WS=0
    [ -n "$WS_PID" ] && WS="$(rss_mb "$WS_PID")"
    SWAP="$(swap_used_mb)"
    COMP="$(compressor_mb)"
    NOW="$(date +%H:%M:%S)"
    echo "$NOW app=${APP}MB ws=${WS}MB swap=${SWAP}MB comp=${COMP}MB" >> "$LOG"

    REASON=""
    [ "$APP" -ge $((APP0 + APP_LIMIT_MB)) ] && REASON="PS5Stream RSS +${APP_LIMIT_MB}MB"
    [ -n "$WS_PID" ] && [ "$WS" -ge $((WS0 + WS_DELTA_LIMIT_MB)) ] && REASON="WindowServer RSS +${WS_DELTA_LIMIT_MB}MB"
    [ "$SWAP" -ge $((SWAP0 + SWAP_DELTA_LIMIT_MB)) ] && REASON="swap +${SWAP_DELTA_LIMIT_MB}MB"
    [ "$COMP" -ge $((COMP0 + COMP_DELTA_LIMIT_MB)) ] && REASON="compressor +${COMP_DELTA_LIMIT_MB}MB"

    if [ -n "$REASON" ]; then
        echo "RED LINE: $REASON" | tee -a "$LOG"
        capture_incident "$REASON" "$APP" "$WS" "$SWAP" "$COMP"
        kill -9 "$PS5_PID" 2>/dev/null || true
        echo "killed $PS5_PID; incident=$INCIDENT" | tee -a "$LOG"
        exit 0
    fi

    if [ $((SECONDS - LAST_TOP)) -ge 15 ]; then
        LAST_TOP=$SECONDS
        echo "--- top $(date +%H:%M:%S) ---" >> "$LOG"
        top_snapshot >> "$LOG"
    fi

    if [ $((SECONDS - LAST_FOOTPRINT)) -ge 30 ]; then
        LAST_FOOTPRINT=$SECONDS
        if command -v footprint >/dev/null 2>&1; then
            echo "--- footprint app $(date +%H:%M:%S) ---" >> "$LOG"
            footprint -p "$PS5_PID" >> "$LOG" 2>&1 || true
            if [ -n "$WS_PID" ] && [ "$SUDO_OK" -eq 1 ]; then
                echo "--- footprint WindowServer $(date +%H:%M:%S) ---" >> "$LOG"
                sudo -n footprint -p "$WS_PID" >> "$LOG" 2>&1 || true
            fi
        fi
    fi

    sleep 2
done

echo "PS5Stream $PS5_PID exited; log=$LOG" | tee -a "$LOG"

```

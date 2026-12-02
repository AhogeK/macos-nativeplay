# HDR idle memory blow-up：代码审计、已加硬上限与专家问题

日期：2026-11-30  
范围：HDR10 Stage 1 在真实 PS5 会话上的内存事故；不涉及色调映射/画质调参。  
状态：**已做代码级封堵，尚未证明 200GB 的唯一根因**。

## 1. 结论摘要

- 事故不是 `/tmp` 垃圾：当前 `/private/tmp` 只有 24K，PS5Stream 相关文件 0 个；事故后残留的 `ps5stream.heartbeat` 只有 388B。
- 应用侧 Swift 容器基本都有界：`pending+ready <= 3`、ready pool 2、Stage0 每环 240、HUD 60、present gap 4096、decode inbox 24、log 256、audio 8。未发现“每个视频帧 append 到 Swift 数组且不清理”的路径。
- 真正没有硬上限的是三类 native 资源：
  1. `CVMetalTextureCache`：创建时没有显式 max age，也从未 flush。HDR 10-bit 每帧的 luma/chroma 比 SDR 更大。
  2. `MTLCommandBuffer`：pre-render/present 没有独立 in-flight 上限；present 失败会提前归还 slot，如果 compositor 回调停住，completion 闭包会继续持有 `CVPixelBuffer` + `CVMetalTexture`。
  3. `/tmp` 诊断文件：stall log 每个 stall 新建一个文件，frame dump 每个 V 新建一个目录，均没有数量上限（但都很小，实测不会产生 200GB）。
- 已加：texture cache 0.5s max age + 每秒 flush；pre-render/present 各最多 4 个 in-flight；stall 8 个 / dump 4 个 / 24h 清理；microphone 100ms；watchdog log 1MB；HUD 增加 `SYS/SWAP`；`MemoryGuard` 在 own ≥2GB、system free <256MB 或 swap ≥8GB 时停止串流。
- 仍不能排除 WindowServer/EDR 侧泄漏：事故日志里 WindowServer 主线程曾卡在 APFS/`AppleFSCompressionTypeZlib`，`displayState OFF`，并在 04:12:38 被 watchdog 杀掉；HDR 的 EDR layer 与低延迟 `displaySyncEnabled=false` 是下一优先怀疑对象。

## 2. 事故时间线与证据

### 2.1 现象

用户报告：HDR 串流开着但空闲时，系统内存到 **200+ GB**、swap **60+ GB**，机器卡到无法操作；发生过两次，两次都与 HDR 打开且空闲相关。第一次表现为 WindowServer 被杀后整次登录会话退出，第二次是 04:58:41 的系统重启。

### 2.2 第一次：WindowServer watchdog

- `WindowServer main thread 40 seconds since last successful checkin`，随后 `Window Server exited, closing down the session immediately`、`logoutType: Logout`、`directLogoutReason: WindowServerExited`。
- 崩溃报告：`/Library/Logs/DiagnosticReports/WindowServer-2026-11-30-041238.ips`。
- spin：`/Library/Logs/DiagnosticReports/WindowServer_2026-11-30-041253_Jonahs-MacBook-Pro.userspace_watchdog_timeout.spin`。
- spin 中主线程卡在 APFS/`AppleFSCompressionTypeZlib`，`displayState OFF`；有 `blocked by semaphore owned by PS5Stream [57988]`，同时 coreaudiod 报 `HALS_IOEngine2::PauseAllContexts: still waiting after ... 66 seconds`。
- PS5Stream 当时已运行 881.9s（约 03:57:56 启动），RSS 1.17 GB；日志有 `AUHAL DeviceListener: Device 75 died!` 和 `HALC_ProxyIOContext::IOWorkLoop: skipping cycle due to overload`。
- 这组证据能说明 WindowServer 被卡死，但**不能证明**是 PS5Stream 的 HDR 分配直接造成；音频设备死亡也是同段时间的异常。

### 2.3 第二次：04:58:41 重启

- `kern.boottime = Mon Nov 30 04:58:41 2026`。
- `ResetCounter-2026-11-30-045914.diag`：`Boot failure count: 1`、`Boot faults: btn_rst,finger_reset force_off`。
- 没有捕获到 kernel panic；不能把第二次说成 panic。
- 04:59:33–04:59:59 的当前 build 日志是普通 SDR Catmull 会话，之后正常结束；事故前的 HDR 日志已被本地 smoke 轮转覆盖，无法还原。

### 2.4 旧安装包不是当前 build

- `/Applications/PS5Stream.app` 是旧 1.2.0 (19)，包含 `Recorder`/`NeuralUpscaler`，曾产生 `PS5Stream_2026-11-30-044952...cpu_resource.diag`（PID 12125，footprint 818→922 MB，栈在 `NeuralUpscaler.encode`/`Recorder.capture`）。
- 用户明确：旧安装包已删除，实际一直用 `build/PS5Stream.app`。因此旧 Recorder 的 922MB 不是本次 200GB 的证据；它只能解释一次独立的 CPU/内存诊断。

## 3. 当前 build 的代码审计

### 3.1 已确认有界

| 结构 | 上限 | 位置 |
|---|---:|---|
| decoded pending + ready | 3 | `Renderer.swift:145`, `:745` |
| ready texture pool | 2 slots | `Renderer.swift:249` |
| Stage0 每个时间环 | 240 | `Stage0Trace.swift` `capacity` |
| HUD frame graph | 60 | `Renderer.swift:1105` |
| present gap 采样 | 4096 | `Renderer.swift:205` |
| decode inbox | 24 | `StreamClient.swift:299` |
| chiaki log queue | 256 | `StreamClient.swift:300` |
| audio play queue | 8 | `AudioPlayer.swift:20` |
| HUD metrics / frame times | 每秒重建，不跨帧保留 | `HUDView.swift` |
| latency samples | 每秒 `removeAll` | `Renderer.swift:1290` |

结论：没有发现“Swift 数组每帧 append 且永不清理”的明显泄漏；`latencySamples` 也在 `record()` 每秒钟清空。

### 3.2 发现的无界/弱约束点

#### A. `CVMetalTextureCache` 没有显式生命周期

原始代码：

```swift
CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
```

`describe`/`preRender` 每帧通过 `CVMetalTextureCacheCreateTextureFromImage` 创建 luma/chroma 纹理；HDR 10-bit 的 `r16Unorm`/`rg16Unorm` 每帧更大。虽然 CoreVideo 文档说默认 age 是 1 秒，但代码没有显式约束，也没有任何 `CVMetalTextureCacheFlush`。在 compositor/GPU 卡住时，`CVMetalTexture` 的 completion 闭包可能继续持有源 `CVPixelBuffer`。

#### B. Command buffer 没有独立 in-flight 上限

`preRender` 的 completion 闭包显式捕获：

```swift
_ = (lumaRef, chromaRef, pb)  // keep the source frame alive until the GPU is done
```

`presentReady` 在 drawable 尺寸不匹配或 `queue.makeCommandBuffer()`/encoder 失败时直接 `releaseSlot()`，允许 pre-render 继续取新 slot；如果 `addCompletedHandler` 因 GPU/compositor 停住而不再回调，闭包会继续持有解码帧和纹理。slot 数只有 2，但失败路径/回调停住时没有独立的 command buffer 计数。

#### C. `/tmp` 诊断文件

- `Renderer.swift` 每秒写 `/tmp/ps5stream.heartbeat`；单文件、原子替换，不是 200GB 来源。
- `Stage0Trace.dumpIfStalled` 每 5 秒最多新建一个 `ps5stream-stall-*.log`，没有数量上限。
- `FrameDump` 每次按 V/`--dump-frame` 新建 `ps5stream-dump-<timestamp>/`，没有数量上限。
- 当前 `/tmp` 只有 24K；事故后 `ps5stream.heartbeat` 388B，已删除。

## 4. 已做的修改

### 4.1 `TempArtifacts.swift`（新增）

- 启动时清理 `/tmp`：
  - `ps5stream-dump-*` 最多保留 4 个，超过 24h 删除；
  - `ps5stream-stall-*.log` 最多保留 8 个，超过 24h 删除；
  - 过期 heartbeat 删除。
- `FrameDump` 改用 `TempArtifacts.newDumpDirectory()`。
- `Stage0Trace` 使用 `TempArtifacts.stallLogURL()`，写后 prune。
- `Renderer.deinit` 删除 heartbeat。
- 实测：6 个 dump → 4 个，10 个 stall → 8 个；最终 `/tmp` 24K。

### 4.2 `CVMetalTextureCache`

```swift
let cacheAttributes: [CFString: Any] = [
    kCVMetalTextureCacheMaximumTextureAgeKey: 0.5
]
CVMetalTextureCacheCreate(nil, cacheAttributes as CFDictionary, device, nil, &textureCache)
```

并在 pre-render 中每秒：

```swift
if cacheNow - lastTextureCacheFlush >= 1 {
    lastTextureCacheFlush = cacheNow
    CVMetalTextureCacheFlush(textureCache, 0)
}
```

### 4.3 In-flight 硬上限

- `preRenderInFlight >= 4` 时 pre-render loop 不再取新帧。
- `presentInFlight >= 4` 时 present 直接归还 slot。
- completion handler 中递减计数并 `preRenderWake.signal()`。
- 目的：即使 slot 被失败路径提前归还，或 compositor 不再回调，也不会无限创建 command buffer / 持有解码帧。

### 4.4 系统级止损与 HUD

- `MemoryGuard.swift`：
  - own `phys_footprint >= 2048 MB`
  - 或 system free `< 256 MB`
  - 或 swap used `>= 8192 MB`
  - 任一条件触发 `onMemoryPressure`，`AppDelegate` 停止串流并打印原因。
- HUD 新增一行：
  - `MEM`：app `phys_footprint`
  - `SYS`：free + inactive
  - `SWAP`：`vm.swapusage`
- heartbeat 新增：
  - `hdr yes/no`
  - `inFlight pre/pres`
- watchdog log 超过 1MB 自动重建；microphone pending 限制 100ms。

### 4.5 验证

- `swift build` 通过。
- `swift test --filter FramePlanningTests`：17 tests / 4 suites 全部通过。
- `git diff --check` 通过。
- `Tools/make-app.sh`：`build/PS5Stream.app` build 41。
- `/tmp` 上限实测通过，当前 24K。
- 未提交 commit；代码改动仍在工作区。
- 本次修改的完整代码见 **附录 A**（tracked 文件 `git diff`）和 **附录 B**（新增文件全文）；不依赖专家访问本地仓库。

## 5. 请专家判断

1. **`CVMetalTextureCache` 的 age/flush 是否足够？**  
   0.5s max age + 每秒 flush 是否可能在 command buffer 仍在使用纹理时 evict，导致未定义行为？是否应只在 `preRenderInFlight == 0` 时 flush，或改用 `CVMetalTextureCacheFlush` 的 `options`？

2. **in-flight 上限 4/4 是否合理？**  
   slot 只有 2，但 present 失败会提前归还；4 个 command buffer 是否已经太多？更安全的是 2/2、还是按 `maximumDrawableCount` 设为 3/3？如果 completion 永不回调，当前策略会停住串流（可恢复）而不是继续吃内存——这是否是可接受的降级？

3. **WindowServer/EDR 是否是更可能的根因？**  
   当前 HDR 路径：`CAMetalLayer.pixelFormat=.rgba16Float`、`wantsExtendedDynamicRangeContent=true`、`CGColorSpace.itur_2100_PQ`、`CAEDRMetadata.hdr10(...)`、`maximumDrawableCount=3`、低延迟时 `displaySyncEnabled=false`、每次 present `addPresentedHandler`。在 `presentedTime == 0` fallback 较多时，是否可能造成 `CAMetalDrawable`/WindowServer EDR surface 堆积？建议先降 `maximumDrawableCount` 到 2、HDR 下强制 VSync，还是直接改用 `AVSampleBufferDisplayLayer`/`CAMetalDisplayLink`？

4. **`addPresentedHandler` 与 `addCompletedHandler` 的持有关系**  
   present handler 只捕获 `at`/`fallback`，不捕获 `pb`；completion handler 捕获 `lumaRef/chromaRef/pb`。如果 compositor 卡住，哪一类回调最可能不释放？是否应该把源帧的保活从 completion 闭包移到显式的 `CVMetalTexture`/`CVPixelBuffer` 生命周期对象，以便 watchdog 能统计和强制释放？

5. **MemoryGuard 阈值是否太晚？**  
   当前 own 2GB / free 256MB / swap 8GB 停止串流。事故是 200GB + 60GB swap；8GB swap 时系统可能已经开始卡。建议降到 4GB swap / 1GB own，还是保持当前阈值以避免误杀正常 HDR 使用？触发后是停流、降 HDR，还是直接退出 app 更合适？

6. **如何在不再次搞死系统的前提下拿到根因？**  
   我倾向做一次 **30–60 秒 HDR idle**，同时每 5 秒采样：app `phys_footprint`、WindowServer `phys_footprint`、`vm.swapusage`、`vm_stat`、`ioreg` GPU/WindowServer 状态；内存超过 4GB 或 swap 超过 4GB 立即停止。这个实验设计是否足够？是否应该改用 `vmmap -summary`、`heap`、`leaks`、Metal capture 或 `powermetrics`？需要专家指定最小证据集，避免再次触发 watchdog。

## 6. 当前判断边界

- 已确认：`/tmp` 不是 200GB 来源；Swift 容器不是明显无界；`CVMetalTextureCache`、command buffer 生命周期和 EDR/WindowServer 是剩余的三个可疑层。
- 未确认：200GB 究竟由 app 的 native 纹理/command buffer 造成，还是 WindowServer/EDR 或音频设备死亡链造成。
- 在专家给出第 1–6 条判断前，不建议继续调整 HDR 峰值亮度、色调映射或低延迟策略，以免把内存问题和画质/时序问题混在一起。

## 附录 A：本次修改的完整 `git diff`

基准：工作区 `git diff -- Sources/PS5Stream`。新增文件不在 `git diff` 中，附录 B 给出完整内容。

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
index 277c5e8..4ab872f 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -194,16 +194,23 @@ final class RenderView: NSView {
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
 
@@ -248,7 +255,10 @@ final class RenderView: NSView {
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
@@ -300,6 +310,7 @@ final class RenderView: NSView {
 
     deinit {
         heartbeatTimer?.cancel()
+        try? FileManager.default.removeItem(at: TempArtifacts.heartbeatURL)
         displayLink?.invalidate()
         if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
         if let activity { ProcessInfo.processInfo.endActivity(activity) }
@@ -379,8 +390,9 @@ final class RenderView: NSView {
                 guard can, hasPending, out.width > 0, out.height > 0 else { continue }
                 self.lock.lock()
                 let readyDepth = self.ready.count
+                let tooMany = self.preRenderInFlight >= 4
                 self.lock.unlock()
-                guard readyDepth == 0 else { continue }
+                guard readyDepth == 0, !tooMany else { continue }
                 guard self.readyPool.ensure(width: out.width, height: out.height,
                                             format: .rgba16Float),
                       let slot = self.readyPool.borrow() else { continue }
@@ -768,6 +780,7 @@ final class RenderView: NSView {
         let readyCount = ready.count
         let available = readyPool.available
         let low = lowLatency
+        let hdr = hdrActive
         let lastRecord = lastStats
         let visible = viewVisible
         let noDrawableNow = noDrawable
@@ -800,13 +813,14 @@ final class RenderView: NSView {
         let emitAge = emit > 0 ? now - emit : 0
         let recordAge = now - lastRecord
         let line = String(format:
-            "heartbeat: record age %.1f s, decode age %.1f s, emit age %.1f s, link ticks %d, taken %d, pending %d, ready %d, avail %d, low %@, visible %@, cb c/e/x %d/%d/%d, present cb/fb %d/%d, throttle/pending %d/%d, fail d/t/c/e %d/%d/%d/%d, no_drawable %d, slot %@, pacerHold %@, pacerAgeMs %.1f, cbState %@/%@",
+            "heartbeat: record age %.1f s, decode age %.1f s, emit age %.1f s, link ticks %d, taken %d, pending %d, ready %d, avail %d, low %@, hdr %@, inFlight %d/%d, visible %@, cb c/e/x %d/%d/%d, present cb/fb %d/%d, throttle/pending %d/%d, fail d/t/c/e %d/%d/%d/%d, no_drawable %d, slot %@, pacerHold %@, pacerAgeMs %.1f, cbState %@/%@",
             recordAge, decodeAge, emitAge, ticksNow, takenNow, pendingCount,
-            readyCount, available, low ? "yes" : "no",
-            visible ? "yes" : "no", committed, completed, statusErrors, presents, fallbacks,
+            readyCount, available, low ? "yes" : "no", hdr ? "yes" : "no",
+            preRenderInFlight, presentInFlight, visible ? "yes" : "no",
+            committed, completed, statusErrors, presents, fallbacks,
             throttled, noPending, failures[0], failures[1], failures[2], failures[3],
             noDrawableNow, slotState, pacerHoldActive ? "yes" : "no", pacerAgeMs, cbState, cbError)
-        try? line.write(toFile: "/tmp/ps5stream.heartbeat", atomically: true, encoding: .utf8)
+        try? line.write(toFile: TempArtifacts.heartbeatURL.path, atomically: true, encoding: .utf8)
         if recordAge > 1.5 || decodeAge > 0.5 || emitAge > 0.5 || statusErrors > 0 {
             print(line)
         }
@@ -906,6 +920,11 @@ final class RenderView: NSView {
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
@@ -1018,10 +1037,12 @@ final class RenderView: NSView {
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
@@ -1029,6 +1050,7 @@ final class RenderView: NSView {
             }
         }
         lock.lock()
+        preRenderInFlight += 1
         cbCommitted += 1
         lock.unlock()
         readyPool.markInFlightPreRender(slot)
@@ -1039,6 +1061,13 @@ final class RenderView: NSView {
     }
 
     private func presentReady(_ ready: ReadyFrame, drawable: CAMetalDrawable) -> Bool {
+        lock.lock()
+        let tooMany = presentInFlight >= 4
+        lock.unlock()
+        guard !tooMany else {
+            releaseSlot(ready.slot)
+            return false
+        }
         guard drawable.texture.width == ready.out.width,
               drawable.texture.height == ready.out.height else {
             releaseSlot(ready.slot)
@@ -1121,6 +1150,7 @@ final class RenderView: NSView {
                 self.lock.lock()
                 self.lastCBStatus = String(describing: cb.status)
                 self.cbCompleted += 1
+                self.presentInFlight = max(0, self.presentInFlight - 1)
                 if cb.status != .completed { self.cbStatusErrors += 1 }
                 self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
                 self.lock.unlock()
@@ -1130,6 +1160,7 @@ final class RenderView: NSView {
         cb.present(drawable)
         frame.trace.markPresentCommitted(CACurrentMediaTime())
         lock.lock()
+        presentInFlight += 1
         cbCommitted += 1
         lastPresentProgressAt = CACurrentMediaTime()
         lock.unlock()
@@ -1142,6 +1173,11 @@ final class RenderView: NSView {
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
@@ -1213,6 +1249,17 @@ final class RenderView: NSView {
         line += " | " + Stage0Trace.shared.summary()
         if !extra.isEmpty { line += " | " + extra }
         let perf = performanceSampler.sample()
+        if !memoryGuardTripped,
+           MemoryGuard.shouldStop(ownMB: perf.memoryMB,
+                                  systemFreeMB: perf.systemFreeMB,
+                                  swapUsedMB: perf.swapUsedMB) {
+            memoryGuardTripped = true
+            print(String(format: "render: memory guard tripped: own %.0f MB, free %.0f MB, swap %.0f MB",
+                         perf.memoryMB, perf.systemFreeMB, perf.swapUsedMB))
+            Stage0Trace.shared.event(String(format: "memory guard own %.0f free %.0f swap %.0f",
+                                            perf.memoryMB, perf.systemFreeMB, perf.swapUsedMB))
+            DispatchQueue.main.async { [weak self] in self?.onMemoryPressure?() }
+        }
         let screenLatency = Stage0Trace.shared.latencyPair()
         let metrics = HUDMetrics(
             chip: PerformanceSampler.chipName,
@@ -1225,6 +1272,8 @@ final class RenderView: NSView {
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
index 0ca4bd1..f6d6c37 100644
--- a/Sources/PS5Stream/main.swift
+++ b/Sources/PS5Stream/main.swift
@@ -162,6 +162,13 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
         view.setHUDEnabled(options.hudEnabled)
         view.setHUDOpacity(options.hudOpacity)
         if options.dumpFrame { view.armFrameDump() }
+        view.onMemoryPressure = { [weak self] in
+            guard let self, self.streaming else { return }
+            self.streaming = false
+            self.client.stop()
+            print("app: memory guard stopped the stream to protect the system")
+            self.window?.title = "PS5Stream — stopped: memory pressure"
+        }
         let container = VideoContainer(video: view)
         if let index = options.testOverlayScreen {
             if NSScreen.screens.indices.contains(index) {
@@ -523,6 +530,7 @@ func redirectOutputIfDetached() {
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
    static let ownLimitMB: Double = 2_048
    static let systemFreeLimitMB: Double = 256
    static let swapLimitMB: Double = 8_192

    static func shouldStop(ownMB: Double, systemFreeMB: Double, swapUsedMB: Double) -> Bool {
        if ownMB >= ownLimitMB { return true }
        if swapUsedMB >= swapLimitMB { return true }
        // A failed sample reports zero; never treat "unknown" as critical.
        if systemFreeMB > 0, systemFreeMB < systemFreeLimitMB { return true }
        return false
    }
}

```

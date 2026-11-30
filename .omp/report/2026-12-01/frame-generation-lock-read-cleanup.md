# Frame Generation 锁内状态读取修复与 Git 清理

日期：2026-12-01  
父提交：`e335162`  
当前提交：`e5de95a` `fix: read frame-generation state under lock`  
状态：已提交，工作区干净

## 修复

- `Sources/PS5Stream/Renderer.swift`
  - `onRealOnly`：在 `lock` 内读取 `isFrameGenerationActive`，再按 `realOnlyOutputCount` 入队真实帧。
  - `preRender`：在 `lock` 内同时读取 `readyDepth`、`preRenderInFlight` 和 `isFrameGenerationActive`，再计算 `maxReadyDepth`。
  - `presentReadyLoop`：在 `lock` 内读取 `isFrameGenerationActive`，解锁后使用捕获值判断。
- 并发读取 `frameGeneration` / `cachedMaxFPS` 不再散落在无锁路径上，避免未来 TSan 报告数据竞争。

## 验证

- `swift test`：17 tests / 4 suites，全部通过。
- `Tools/make-app.sh`：`build/PS5Stream.app` build 54，重签成功。
- `git diff --check`：通过。
- 三份未提交报告已纳入 `e5de95a`，`git status` 干净。
- 无残留 `PS5Stream` 进程。

## 完整 diff

以下为 `git show --format= --patch e5de95a` 的完整输出。

```diff
diff --git a/.omp/report/2026-11-30/frame-generation-dispatch-fixes.md b/.omp/report/2026-11-30/frame-generation-dispatch-fixes.md
new file mode 100644
index 0000000..c5e1376
--- /dev/null
+++ b/.omp/report/2026-11-30/frame-generation-dispatch-fixes.md
@@ -0,0 +1,284 @@
+# Frame Generation 调度修复与 SDR 封板报告
+
+日期：2026-11-30  
+基线：`d25cda2`（Clear 4K 着色器未改）  
+提交：`2d8fe2f` `fix: restore frame-generation pre-render depth`  
+状态：已提交；PNG 清理已包含在同一提交中
+
+## 修复
+
+1. **黑屏根因**
+   - `Sources/PS5Stream/Renderer.swift` 的 `preRender` 门禁恢复为：
+     - `tooMany = preRenderInFlight >= 2`
+     - `maxReadyDepth = isFrameGenerationActive ? 2 : 1`
+   - 这避免了启动初期或关闭帧生成时 `maxReadyDepth == 0` 导致 `preRender` 永不执行的黑屏，同时保留 3 槽 `ReadyTexturePool` 中 1 个槽位给正在渲染/上屏的帧。
+
+2. **忙时覆盖丢帧**
+   - `Sources/PS5Stream/FrameInterpolator.swift`
+   - `busy == true` 且 `queuedFrame` 已存在时，不再静默覆盖旧帧；旧帧通过 `onRealOnly` 连发两次，更新 `previousBuffer`/时间戳，然后排队新帧。
+   - 新增 `queuedPrevious`，在 `finish` 处理排队帧前恢复 old previous 状态。
+   - `lumaSAD` 从 `12×12` 降为 `6×6`。
+
+3. **单帧丢包熔断**
+   - `Sources/FramePlanning/FrameGenerationPlan.swift`：`maximumInputGap` 从 `0.050` 收紧为 `0.025`。
+   - 新增 `testSingleDroppedFrameBypassesInterpolation`。
+
+4. **高刷判断统一**
+   - `Renderer.isFrameGenerationActive` 统一用于 `displayLinkTick`、`submit`、`enqueue`、`preRender` 与 HUD。
+   - 60Hz 屏幕自动回到低延迟直通路径。
+
+5. **仓库清理**
+   - 从 Git 跟踪移除 `.omp/report/2026-11-30/` 下 11 张 PNG；保留 `.md`/`.log`。
+
+## 实测
+
+### 关闭 Frame Gen（真实 PS5 SDR）
+
+- 启动命令：`--host 192.168.5.224 --windowed --seconds 12`
+- 结果：正常出图，`native 1080p60 SDR · Clear 4K`，`60 FPS`
+- `GPU 1.39–1.84 ms`，`latency P50 2 ms`，无黑屏。
+
+### 开启 Frame Gen（真实 PS5 SDR）
+
+- 启动命令：`--host 192.168.5.224 --windowed --seconds 22`
+- 结果：正常出图，无黑屏；输出 `117–120 FPS`，没有 `111 FPS` 样本
+- 稳态多数为 `119–120 FPS`；启动初期有 `117/118` 预热样本
+- `GPU 1.84–2.12 ms`，`latency P50 36–49 ms`
+- `skipped 0–3`，`queue peak 5–6`，`present gap 8.0–8.2/10.7–22.3 ms`
+
+### 自动检查
+
+- `swift test`：17 tests / 4 suites，全部通过
+- `Tools/make-app.sh`：`build/PS5Stream.app` build 52，重签成功
+- `git diff --check`：通过
+- 提交前无旧 `PS5Stream` 测试进程；测试进程均已退出
+
+## 完整 diff
+
+以下为 `git show --format= --patch 2d8fe2f` 的完整输出。
+
+```diff
+diff --git a/.omp/report/2026-11-30/ane-probe/ane-400.png b/.omp/report/2026-11-30/ane-probe/ane-400.png
+deleted file mode 100644
+index f363576..0000000
+Binary files a/.omp/report/2026-11-30/ane-probe/ane-400.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/ane-probe/bilinear-400.png b/.omp/report/2026-11-30/ane-probe/bilinear-400.png
+deleted file mode 100644
+index 77cec43..0000000
+Binary files a/.omp/report/2026-11-30/ane-probe/bilinear-400.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/ane-probe/compare-400.png b/.omp/report/2026-11-30/ane-probe/compare-400.png
+deleted file mode 100644
+index cccae1f..0000000
+Binary files a/.omp/report/2026-11-30/ane-probe/compare-400.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/frame-generation/real-120fps.png b/.omp/report/2026-11-30/frame-generation/real-120fps.png
+deleted file mode 100644
+index 06c2dc6..0000000
+Binary files a/.omp/report/2026-11-30/frame-generation/real-120fps.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/vt-fi-probe/compare-400.png b/.omp/report/2026-11-30/vt-fi-probe/compare-400.png
+deleted file mode 100644
+index 3737d2a..0000000
+Binary files a/.omp/report/2026-11-30/vt-fi-probe/compare-400.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/vt-fi-probe/fi-crop.png b/.omp/report/2026-11-30/vt-fi-probe/fi-crop.png
+deleted file mode 100644
+index b0aca0f..0000000
+Binary files a/.omp/report/2026-11-30/vt-fi-probe/fi-crop.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/vt-fi-probe/fi.png b/.omp/report/2026-11-30/vt-fi-probe/fi.png
+deleted file mode 100644
+index 9a97b2b..0000000
+Binary files a/.omp/report/2026-11-30/vt-fi-probe/fi.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/vt-fi-probe/next-crop.png b/.omp/report/2026-11-30/vt-fi-probe/next-crop.png
+deleted file mode 100644
+index 959f948..0000000
+Binary files a/.omp/report/2026-11-30/vt-fi-probe/next-crop.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/vt-fi-probe/next.png b/.omp/report/2026-11-30/vt-fi-probe/next.png
+deleted file mode 100644
+index 2f86701..0000000
+Binary files a/.omp/report/2026-11-30/vt-fi-probe/next.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/vt-fi-probe/prev-crop.png b/.omp/report/2026-11-30/vt-fi-probe/prev-crop.png
+deleted file mode 100644
+index d56b531..0000000
+Binary files a/.omp/report/2026-11-30/vt-fi-probe/prev-crop.png and /dev/null differ
+diff --git a/.omp/report/2026-11-30/vt-fi-probe/prev.png b/.omp/report/2026-11-30/vt-fi-probe/prev.png
+deleted file mode 100644
+index 8e50f0a..0000000
+Binary files a/.omp/report/2026-11-30/vt-fi-probe/prev.png and /dev/null differ
+diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
+index 36aff90..d5f253a 100644
+--- a/Sources/FramePlanning/FrameGenerationPlan.swift
++++ b/Sources/FramePlanning/FrameGenerationPlan.swift
+@@ -8,7 +8,7 @@ import Foundation
+ /// testable without an ANE.
+ public struct FrameGenerationPlan {
+     public static let minimumRefreshHz = 100.0
+-    public static let maximumInputGap: CFTimeInterval = 0.050
++    public static let maximumInputGap: CFTimeInterval = 0.025
+     public static let sceneCutThreshold = 0.15
+ 
+     /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
+diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
+index ace2d15..6720433 100644
+--- a/Sources/PS5Stream/FrameInterpolator.swift
++++ b/Sources/PS5Stream/FrameInterpolator.swift
+@@ -39,6 +39,7 @@ final class FrameInterpolator {
+     private var lastPairLogAt: CFTimeInterval = 0
+     private(set) var lastLatencyMs: Double = 0
+     private var queuedFrame: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval, receivedAt: CFTimeInterval)?
++    private var queuedPrevious: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval)?
+ 
+     private let width = 1920
+     private let height = 1080
+@@ -127,6 +128,18 @@ final class FrameInterpolator {
+             return
+         }
+         if busy {
++            if let old = queuedFrame {
++                queuedPrevious = (old.buffer, old.pts, old.decodedAt)
++                previousBuffer = old.buffer
++                previousPTS = old.pts
++                lastDecodeAt = old.decodedAt
++                queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
++                lock.unlock()
++                // Emit the displaced source twice so its two downstream beats are not lost.
++                onRealOnly?(old.buffer, old.pts, old.receivedAt)
++                onRealOnly?(old.buffer, old.pts, old.receivedAt)
++                return
++            }
+             queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
+             lock.unlock()
+             return
+@@ -147,6 +160,7 @@ final class FrameInterpolator {
+         active = false
+         busy = false
+         queuedFrame = nil
++        queuedPrevious = nil
+         generation += 1
+         previousBuffer = nil
+         previousPTS = nil
+@@ -272,6 +286,12 @@ final class FrameInterpolator {
+         if generation == self.generation {
+             busy = false
+             if let queuedFrame {
++                if let queuedPrevious {
++                    previousBuffer = queuedPrevious.buffer
++                    previousPTS = queuedPrevious.pts
++                    lastDecodeAt = queuedPrevious.decodedAt
++                    self.queuedPrevious = nil
++                }
+                 next = queuedFrame
+                 self.queuedFrame = nil
+                 busy = true
+@@ -400,7 +420,7 @@ final class FrameInterpolator {
+               let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return 1 }
+         let strideA = CVPixelBufferGetBytesPerRowOfPlane(a, 0)
+         let strideB = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
+-        let grid = 12
++        let grid = 6
+         var sum = 0
+         for gy in 0..<grid {
+             let y = min(height - 1, gy * height / grid)
+diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
+index 5641d19..36de2fa 100644
+--- a/Sources/PS5Stream/Renderer.swift
++++ b/Sources/PS5Stream/Renderer.swift
+@@ -177,7 +177,10 @@ final class RenderView: NSView {
+     /// only the newest one threw away the first of every pair; a short queue shows both on
+     /// successive refreshes instead. Capped so a slow display can't build up latency.
+     private var pending: [QueuedFrame] = []
+-    private var queueLimit: Int { frameGeneration ? 6 : 3 }
++    private var isFrameGenerationActive: Bool {
++        FrameGenerationPlan.isActive(enabled: frameGeneration, refreshHz: cachedMaxFPS)
++    }
++    private var queueLimit: Int { isFrameGenerationActive ? 6 : 3 }
+     private var ready: [ReadyFrame] = []
+     private let readyPool: ReadyTexturePool
+     private let preRenderWake = DispatchSemaphore(value: 0)
+@@ -518,7 +521,8 @@ final class RenderView: NSView {
+                     let readyDepth = self.ready.count
+                     let tooMany = self.preRenderInFlight >= 2
+                     self.lock.unlock()
+-                    guard readyDepth < 2, !tooMany else { return }
++                    let maxReadyDepth = self.isFrameGenerationActive ? 2 : 1
++                    guard readyDepth < maxReadyDepth, !tooMany else { return }
+                     let poolFormat: MTLPixelFormat = .rgba16Float
+                     guard self.readyPool.ensure(width: out.width, height: out.height,
+                                                 format: poolFormat),
+@@ -571,7 +575,7 @@ final class RenderView: NSView {
+                     let low = self.lowLatency
+                     let paused = self.renderingPaused
+                     self.lock.unlock()
+-                    guard low, !paused, !self.frameGeneration else { return }
++                    guard low, !paused, !self.isFrameGenerationActive else { return }
+                     self.presentReadyLoop()
+                 }
+                 if stop { return }
+@@ -584,7 +588,7 @@ final class RenderView: NSView {
+             var finished = false
+             autoreleasepool {
+                 lock.lock()
+-                guard lowLatency, !renderingPaused, !frameGeneration, !ready.isEmpty else {
++                guard lowLatency, !renderingPaused, !isFrameGenerationActive, !ready.isEmpty else {
+                     lock.unlock()
+                     finished = true
+                     return
+@@ -787,11 +791,11 @@ final class RenderView: NSView {
+                                        duration: CFTimeInterval) {
+         lock.lock()
+         guard !renderStop, !renderingPaused, cachedHasWindow else { lock.unlock(); return }
+-        guard !lowLatency || frameGeneration else { lock.unlock(); return }
++        guard !lowLatency || isFrameGenerationActive else { lock.unlock(); return }
+         // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
+         // Pacing reads only the display link's target clock: the present blit after the fact can
+         // no longer steal the next beat.
+-        let interval = frameGeneration
++        let interval = isFrameGenerationActive
+             ? FrameGenerationPlan.frameGenerationInterval(refreshHz: cachedMaxFPS)
+             : max(1.0 / 60.0, duration)
+         if !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: interval) {
+@@ -1043,7 +1047,7 @@ final class RenderView: NSView {
+                                decodedAt: decodeAt)
+         Stage0Trace.shared.received(trace.receivedAt)
+         lock.lock()
+-        let useInterpolation = frameGeneration && cachedMaxFPS >= FrameGenerationPlan.minimumRefreshHz - 0.5
++        let useInterpolation = isFrameGenerationActive
+         lock.unlock()
+         if useInterpolation, frameInterpolator.canAccept(pixelBuffer) {
+             frameInterpolator.submit(pixelBuffer, decodedAt: decodeAt,
+@@ -1089,7 +1093,7 @@ final class RenderView: NSView {
+         realAgeSamples.append((now - decodeAt) * 1000)
+         if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
+         pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
+-        while pending.count + ready.count > (frameGeneration ? 6 : 3) {
++        while pending.count + ready.count > (isFrameGenerationActive ? 6 : 3) {
+             if pending.count > 1 {
+                 pending.removeFirst()
+                 dropped += 1
+@@ -1841,9 +1845,7 @@ final class RenderView: NSView {
+             upscaleName = "Off · Catmull \(out.0)×\(out.1)"
+         }
+         let hdr = hdrActive
+-        let frameGenActive = frameGeneration
+-            && cachedMaxFPS >= FrameGenerationPlan.minimumRefreshHz - 0.5
+-            && !hdrActive
++        let frameGenActive = isFrameGenerationActive && !hdrActive
+         let fiMs = frameGenActive ? frameInterpolator.currentLatencyMs() : 0
+         let pacerHoldNow = pacerHolds
+         let pacerHoldDelta = pacerHoldNow - lastPacerHoldSample
+diff --git a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+index f2f2dfa..66e6b27 100644
+--- a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
++++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+@@ -30,6 +30,12 @@ final class FrameGenerationPlanTests: XCTestCase {
+                                                             sad: 0.01))
+     }
+ 
++    func testSingleDroppedFrameBypassesInterpolation() {
++        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
++                                                             current: 1.0333,
++                                                             sad: 0.01))
++    }
++
+     func testPacketLossBypassesInterpolation() {
+         XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                              current: 1.080,
+
+```
diff --git a/.omp/report/2026-11-30/frame-generation-route-a-60hz-pacing.md b/.omp/report/2026-11-30/frame-generation-route-a-60hz-pacing.md
new file mode 100644
index 0000000..560af2a
--- /dev/null
+++ b/.omp/report/2026-11-30/frame-generation-route-a-60hz-pacing.md
@@ -0,0 +1,230 @@
+# Frame Generation 路线 A：60Hz 节拍修复与封板报告
+
+日期：2026-11-30  
+基线：`d25cda2`（Clear 4K 着色器未改）  
+上一提交：`2d8fe2f`  
+当前提交：`e335162` `fix: keep 60 Hz and frame-generation beats stable`  
+状态：已提交；报告未纳入提交
+
+## 结论
+
+- 采用路线 A：修复默认 60 fps VSync 的零容差跳拍，放宽正常 Wi-Fi 抖动熔断，接受 Apple `VTFrameProcessor` 在极高码率瞬间的 `114–120 FPS` 上限。
+- 真实 PS5 SDR 关闭插帧：`58–61 FPS`，没有 `56 FPS`，无黑屏；`GPU 1.5–1.9 ms`，`P50 2 ms`。
+- 真实 PS5 SDR 开启插帧：`115–120 FPS`，无 `80+ FPS`，无黑屏；高码率 `19–26 Mbit/s`，`FI 13.9–14.2 ms`。
+- `VTOpticalFlowConfiguration` 实测 `19.60–31.79 ms`，不接入；`VTLowLatencyFrameInterpolationConfiguration` 没有 `qualityPrioritization` 可调。
+
+## 修改
+
+1. **60 Hz VSync 容差**
+   - `FrameGenerationPlan.normalVSyncInterval = 0.85 / 60.0`。
+   - `Renderer.displayLinkTick` 的非插帧路径改用该值，避免显示链路目标时间戳微秒级抖动导致整拍丢弃。
+   - 新增 `testNormalVSyncIntervalAllowsSixtyHertzJitter`。
+
+2. **输入丢帧熔断**
+   - `FrameGenerationPlan.maximumInputGap` 从 `0.025` 调整为 `0.035`。
+   - 正常 `25–27 ms` 的 Wi-Fi 抖动不再被误判为丢帧。
+   - 测试覆盖：`33.3 ms` 仍插值，`40 ms` 熔断。
+
+3. **真实帧双拍与队列**
+   - `FrameGenerationPlan.realOnlyOutputCount`：Frame Gen 激活 2，关闭 1。
+   - `FrameGenerationPlan.queueLimit`：激活 8，关闭 3。
+   - 队列溢出只移除最旧 `pending`；没有 pending 时丢弃新入帧，不再删除已生成的 `ready` 帧。
+   - `FrameInterpolator` 忙时只发一次 `onRealOnly`，由 Renderer 统一扩拍，避免重复成 4 拍。
+
+## 实测
+
+### 关闭 Frame Gen
+
+- 真实 PS5 SDR，高码率：
+  - `in/shown 58–61 FPS`
+  - 无 `56 FPS`、无黑屏
+  - `GPU 1.5–1.9 ms`
+  - `P50 2 ms`
+  - `present gap 15.4–17.6/22.7–28.5 ms`
+
+### 开启 Frame Gen
+
+- 真实 PS5 SDR，`19–26 Mbit/s`：
+  - `in 115–121 FPS`
+  - `shown 115–120 FPS`
+  - 无 `80+ FPS`
+  - 无黑屏
+  - `GPU 1.71–2.13 ms`
+  - `FI 13.75–14.20 ms`
+  - `queue peak 4–7`
+
+## 检查
+
+- `swift test`：通过
+- `Tools/make-app.sh`：`build/PS5Stream.app` build 53
+- `git diff --check`：通过
+- 本轮测试进程已退出；无我启动的 `PS5Stream` 残留
+
+## 完整 diff
+
+以下为提交 `e335162` 的完整 diff。
+
+```diff
+diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
+index d5f253a..dfd6860 100644
+--- a/Sources/FramePlanning/FrameGenerationPlan.swift
++++ b/Sources/FramePlanning/FrameGenerationPlan.swift
+@@ -8,7 +8,7 @@ import Foundation
+ /// testable without an ANE.
+ public struct FrameGenerationPlan {
+     public static let minimumRefreshHz = 100.0
+-    public static let maximumInputGap: CFTimeInterval = 0.025
++    public static let maximumInputGap: CFTimeInterval = 0.035
+     public static let sceneCutThreshold = 0.15
+ 
+     /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
+@@ -16,10 +16,24 @@ public struct FrameGenerationPlan {
+     /// at the same target timestamp (0 ms).
+     public static let frameGenerationBeatAllowance = 0.85
+ 
++    /// Default 60 fps VSync uses the same jitter allowance as frame generation. A raw
++    /// 16.6667 ms floor drops a whole beat when the display link target is microseconds short.
++    public static let normalVSyncInterval: CFTimeInterval = frameGenerationBeatAllowance / 60.0
++
+     public static func isActive(enabled: Bool, refreshHz: Double) -> Bool {
+         enabled && refreshHz >= minimumRefreshHz - 0.5
+     }
+ 
++    /// A real-only source frame must fill every display beat of its source interval.
++    public static func realOnlyOutputCount(frameGenerationActive: Bool) -> Int {
++        frameGenerationActive ? 2 : 1
++    }
++
++    /// The double-beat pipeline needs room for generated pairs without dropping them.
++    public static func queueLimit(frameGenerationActive: Bool) -> Int {
++        frameGenerationActive ? 8 : 3
++    }
++
+     public static func midpoint(previous: CFTimeInterval, current: CFTimeInterval) -> CFTimeInterval {
+         (previous + current) * 0.5
+     }
+diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
+index 6720433..53c5939 100644
+--- a/Sources/PS5Stream/FrameInterpolator.swift
++++ b/Sources/PS5Stream/FrameInterpolator.swift
+@@ -135,8 +135,7 @@ final class FrameInterpolator {
+                 lastDecodeAt = old.decodedAt
+                 queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
+                 lock.unlock()
+-                // Emit the displaced source twice so its two downstream beats are not lost.
+-                onRealOnly?(old.buffer, old.pts, old.receivedAt)
++                // Renderer expands this real frame to every display beat it owes.
+                 onRealOnly?(old.buffer, old.pts, old.receivedAt)
+                 return
+             }
+diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
+index 36de2fa..789ff4e 100644
+--- a/Sources/PS5Stream/Renderer.swift
++++ b/Sources/PS5Stream/Renderer.swift
+@@ -180,7 +180,9 @@ final class RenderView: NSView {
+     private var isFrameGenerationActive: Bool {
+         FrameGenerationPlan.isActive(enabled: frameGeneration, refreshHz: cachedMaxFPS)
+     }
+-    private var queueLimit: Int { isFrameGenerationActive ? 6 : 3 }
++    private var queueLimit: Int {
++        FrameGenerationPlan.queueLimit(frameGenerationActive: isFrameGenerationActive)
++    }
+     private var ready: [ReadyFrame] = []
+     private let readyPool: ReadyTexturePool
+     private let preRenderWake = DispatchSemaphore(value: 0)
+@@ -303,8 +305,13 @@ final class RenderView: NSView {
+             self?.enqueueInterpolated(output)
+         }
+         frameInterpolator.onRealOnly = { [weak self] pixelBuffer, pts, receivedAt in
++            guard let self else { return }
+             let trace = FrameTrace(receivedAt: receivedAt, decodedAt: pts.seconds)
+-            self?.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
++            let count = FrameGenerationPlan.realOnlyOutputCount(
++                frameGenerationActive: self.isFrameGenerationActive)
++            for _ in 0..<count {
++                self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
++            }
+         }
+         if frameGeneration { _ = frameInterpolator.start() }
+         let cacheAttributes: [CFString: Any] = [
+@@ -797,7 +804,7 @@ final class RenderView: NSView {
+         // no longer steal the next beat.
+         let interval = isFrameGenerationActive
+             ? FrameGenerationPlan.frameGenerationInterval(refreshHz: cachedMaxFPS)
+-            : max(1.0 / 60.0, duration)
++            : FrameGenerationPlan.normalVSyncInterval
+         if !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: interval) {
+             if nativeDrainBeats > 0 {
+                 nativeDrainBeats -= 1
+@@ -1092,19 +1099,20 @@ final class RenderView: NSView {
+         frameGapSince = now
+         realAgeSamples.append((now - decodeAt) * 1000)
+         if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
+-        pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
+-        while pending.count + ready.count > (isFrameGenerationActive ? 6 : 3) {
+-            if pending.count > 1 {
++        while pending.count + ready.count >= queueLimit {
++            if !pending.isEmpty {
+                 pending.removeFirst()
+                 dropped += 1
+-            } else if let old = ready.first {
+-                ready.removeFirst()
+-                releaseSlot(old.slot)
+-                dropped += 1
+             } else {
++                // Every pool slot is already generated; drop this new source frame rather than
++                // deleting work that is ready to present.
++                dropped += 1
+                 break
+             }
+         }
++        if pending.count + ready.count < queueLimit {
++            pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
++        }
+         queuePeak = max(queuePeak, pending.count + ready.count)
+         preRenderWake.signal()
+         received += 1
+diff --git a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+index 66e6b27..08c0c5f 100644
+--- a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
++++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+@@ -24,17 +24,35 @@ final class FrameGenerationPlanTests: XCTestCase {
+                           FrameGenerationPlan.outputInterval(refreshHz: 120))
+     }
+ 
++    func testNormalVSyncIntervalAllowsSixtyHertzJitter() {
++        XCTAssertEqual(FrameGenerationPlan.normalVSyncInterval,
++                       0.85 / 60.0, accuracy: 1e-12)
++    }
++
+     func testNormalStaticGapInterpolates() {
+         XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                             current: 1.016,
+                                                             sad: 0.01))
+     }
+ 
+-    func testSingleDroppedFrameBypassesInterpolation() {
++    func testNormalJitterWithin35msStillInterpolates() {
++        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
++                                                            current: 1.0333,
++                                                            sad: 0.01))
++    }
++
++    func testFortyMsGapBypassesInterpolation() {
+         XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+-                                                             current: 1.0333,
++                                                             current: 1.040,
+                                                              sad: 0.01))
+     }
++    func testRealOnlyFramesKeepTheDisplayBeat() {
++        XCTAssertEqual(FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive: true), 2)
++        XCTAssertEqual(FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive: false), 1)
++        XCTAssertEqual(FrameGenerationPlan.queueLimit(frameGenerationActive: true), 8)
++        XCTAssertEqual(FrameGenerationPlan.queueLimit(frameGenerationActive: false), 3)
++    }
++
+ 
+     func testPacketLossBypassesInterpolation() {
+         XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+
+```
diff --git a/.omp/report/2026-11-30/frame-generation-throughput-and-scheduler.md b/.omp/report/2026-11-30/frame-generation-throughput-and-scheduler.md
new file mode 100644
index 0000000..35da030
--- /dev/null
+++ b/.omp/report/2026-11-30/frame-generation-throughput-and-scheduler.md
@@ -0,0 +1,195 @@
+# Frame Generation 吞吐探针与调度修复报告
+
+日期：2026-11-30  
+基线：`d25cda2`（Clear 4K 着色器未改）  
+当前 HEAD：`2d8fe2f`  
+状态：工作区有未提交调度改动；未 commit
+
+## 结论
+
+- `VTOpticalFlowConfiguration` **不能**替换现有 `VTLowLatencyFrameInterpolation`：1080p `.normal` 实测中位 `22.67 ms`，540p `.normal` `19.60 ms`，均超过 `5 ms` 门槛。
+- 因此没有实现 Step 2 的“硬件光流 + Metal 双向 Warp”；该路径在当前硬件/系统上没有吞吐优势。
+- Step 3 的调度修复已完成：
+  - Frame Gen 激活时真实帧通过 `onRealOnly` 成对输出 2 拍；
+  - `queueLimit` 提到 8；
+  - 队列溢出只丢最旧 `pending` 或新入帧，不再删已生成的 `ready` 帧；
+  - `FrameInterpolator` 忙时只发一次回调，由 Renderer 统一扩拍，避免 4 拍。
+- 真实 PS5 高码率 SDR 测试没有黑屏，未再出现 `80+ FPS`；但输出为 `114–120 FPS`，仍未稳定在 `119–120`，吞吐瓶颈仍在 `VTFrameProcessor`。
+
+## Step 1 光流探针
+
+探针路径：`/tmp/vt-of-probe/probe.swift`（已按清理要求删除）  
+结果日志：`/tmp/vt-of-probe/result.txt`（已按清理要求删除）
+
+| 配置 | 中位耗时 | P95 |
+|---|---:|---:|
+| 1920×1080 `.normal` | 22.67 ms | 26.25 ms |
+| 1920×1080 `.quality` | 31.79 ms | 36.26 ms |
+| 960×540 `.normal` | 19.60 ms | 22.67 ms |
+| 960×540 `.quality` | 26.90 ms | 31.43 ms |
+
+补充：
+
+- `VTOpticalFlowConfiguration` 只有 `.normal` / `.quality`，没有 `.low`。
+- `VTLowLatencyFrameInterpolationConfiguration` 没有 `qualityPrioritization` 可调。
+- 光流输出为 `240×135`、像素格式 `2C0h`；输入支持 10-bit `x420`，SDR 的 8-bit `420v` 还需要额外转换。
+
+## Step 3 调度改动
+
+### 真实帧双拍
+
+- `Sources/FramePlanning/FrameGenerationPlan.swift`
+  - 新增 `realOnlyOutputCount(frameGenerationActive:)`：激活 2，关闭 1。
+  - 新增 `queueLimit(frameGenerationActive:)`：激活 8，关闭 3。
+- `Sources/PS5Stream/Renderer.swift`
+  - `queueLimit` 改用上述策略。
+  - `onRealOnly` 按 `realOnlyOutputCount` 连续入队 1/2 帧。
+  - 溢出策略：`while pending + ready >= queueLimit` 时优先移除最旧 `pending`；若 `pending` 为空则丢弃新入帧，绝不再删除已生成的 `ready` 帧。
+- `Sources/PS5Stream/FrameInterpolator.swift`
+  - 忙时 displaced frame 只发一次 `onRealOnly`；由 Renderer 统一扩拍，避免重复两拍变成四拍。
+- 新增测试 `testRealOnlyFramesKeepTheDisplayBeat`，验证 2/1 拍与 8/3 队列上限。
+
+## 实测
+
+### Frame Gen 关闭
+
+- 真实 PS5 SDR：正常出图，`60 FPS`，`GPU 1.40 ms`，`P50 2 ms`，无黑屏。
+
+### Frame Gen 开启
+
+- 真实 PS5 SDR，高码率 `20–36 Mbit/s`：
+  - `in 115–121 FPS`
+  - `shown 114–120 FPS`
+  - 无 `80+ FPS` 样本
+  - 无黑屏
+  - `GPU 1.59–2.07 ms`
+  - `FI 13.75–18.11 ms`
+  - `queue peak 5–8`
+- 仍未达到稳定 `119–120`：输入帧间隔 `16–27 ms`，`VTFrameProcessor` 串行耗时仍接近或超过 `16.67 ms` 源帧预算。
+
+### 检查
+
+- `swift test`：全部通过
+- `Tools/make-app.sh`：`build/PS5Stream.app` build 53，重签成功
+- `git diff --check`：通过
+- 本轮测试启动的 `PS5Stream` 已退出；当前仅保留你自己启动的 `--no-hdr` 实例
+- `/tmp/vt-of-probe` 及测试日志已删除
+
+## 完整 diff
+
+以下为当前工作区相对 HEAD `2d8fe2f` 的完整 diff。
+
+```diff
+diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
+index d5f253a..e1f9252 100644
+--- a/Sources/FramePlanning/FrameGenerationPlan.swift
++++ b/Sources/FramePlanning/FrameGenerationPlan.swift
+@@ -20,6 +20,16 @@ public struct FrameGenerationPlan {
+         enabled && refreshHz >= minimumRefreshHz - 0.5
+     }
+ 
++    /// A real-only source frame must fill every display beat of its source interval.
++    public static func realOnlyOutputCount(frameGenerationActive: Bool) -> Int {
++        frameGenerationActive ? 2 : 1
++    }
++
++    /// The double-beat pipeline needs room for generated pairs without dropping them.
++    public static func queueLimit(frameGenerationActive: Bool) -> Int {
++        frameGenerationActive ? 8 : 3
++    }
++
+     public static func midpoint(previous: CFTimeInterval, current: CFTimeInterval) -> CFTimeInterval {
+         (previous + current) * 0.5
+     }
+diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
+index 6720433..53c5939 100644
+--- a/Sources/PS5Stream/FrameInterpolator.swift
++++ b/Sources/PS5Stream/FrameInterpolator.swift
+@@ -135,8 +135,7 @@ final class FrameInterpolator {
+                 lastDecodeAt = old.decodedAt
+                 queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
+                 lock.unlock()
+-                // Emit the displaced source twice so its two downstream beats are not lost.
+-                onRealOnly?(old.buffer, old.pts, old.receivedAt)
++                // Renderer expands this real frame to every display beat it owes.
+                 onRealOnly?(old.buffer, old.pts, old.receivedAt)
+                 return
+             }
+diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
+index 36de2fa..bf81e15 100644
+--- a/Sources/PS5Stream/Renderer.swift
++++ b/Sources/PS5Stream/Renderer.swift
+@@ -180,7 +180,9 @@ final class RenderView: NSView {
+     private var isFrameGenerationActive: Bool {
+         FrameGenerationPlan.isActive(enabled: frameGeneration, refreshHz: cachedMaxFPS)
+     }
+-    private var queueLimit: Int { isFrameGenerationActive ? 6 : 3 }
++    private var queueLimit: Int {
++        FrameGenerationPlan.queueLimit(frameGenerationActive: isFrameGenerationActive)
++    }
+     private var ready: [ReadyFrame] = []
+     private let readyPool: ReadyTexturePool
+     private let preRenderWake = DispatchSemaphore(value: 0)
+@@ -303,8 +305,13 @@ final class RenderView: NSView {
+             self?.enqueueInterpolated(output)
+         }
+         frameInterpolator.onRealOnly = { [weak self] pixelBuffer, pts, receivedAt in
++            guard let self else { return }
+             let trace = FrameTrace(receivedAt: receivedAt, decodedAt: pts.seconds)
+-            self?.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
++            let count = FrameGenerationPlan.realOnlyOutputCount(
++                frameGenerationActive: self.isFrameGenerationActive)
++            for _ in 0..<count {
++                self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
++            }
+         }
+         if frameGeneration { _ = frameInterpolator.start() }
+         let cacheAttributes: [CFString: Any] = [
+@@ -1092,19 +1099,20 @@ final class RenderView: NSView {
+         frameGapSince = now
+         realAgeSamples.append((now - decodeAt) * 1000)
+         if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
+-        pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
+-        while pending.count + ready.count > (isFrameGenerationActive ? 6 : 3) {
+-            if pending.count > 1 {
++        while pending.count + ready.count >= queueLimit {
++            if !pending.isEmpty {
+                 pending.removeFirst()
+                 dropped += 1
+-            } else if let old = ready.first {
+-                ready.removeFirst()
+-                releaseSlot(old.slot)
+-                dropped += 1
+             } else {
++                // Every pool slot is already generated; drop this new source frame rather than
++                // deleting work that is ready to present.
++                dropped += 1
+                 break
+             }
+         }
++        if pending.count + ready.count < queueLimit {
++            pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
++        }
+         queuePeak = max(queuePeak, pending.count + ready.count)
+         preRenderWake.signal()
+         received += 1
+diff --git a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+index 66e6b27..8884974 100644
+--- a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
++++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+@@ -35,6 +35,13 @@ final class FrameGenerationPlanTests: XCTestCase {
+                                                              current: 1.0333,
+                                                              sad: 0.01))
+     }
++    func testRealOnlyFramesKeepTheDisplayBeat() {
++        XCTAssertEqual(FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive: true), 2)
++        XCTAssertEqual(FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive: false), 1)
++        XCTAssertEqual(FrameGenerationPlan.queueLimit(frameGenerationActive: true), 8)
++        XCTAssertEqual(FrameGenerationPlan.queueLimit(frameGenerationActive: false), 3)
++    }
++
+ 
+     func testPacketLossBypassesInterpolation() {
+         XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+
+```
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 789ff4e..20d7ece 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -306,9 +306,12 @@ final class RenderView: NSView {
         }
         frameInterpolator.onRealOnly = { [weak self] pixelBuffer, pts, receivedAt in
             guard let self else { return }
+            self.lock.lock()
+            let generationActive = self.isFrameGenerationActive
+            self.lock.unlock()
             let trace = FrameTrace(receivedAt: receivedAt, decodedAt: pts.seconds)
             let count = FrameGenerationPlan.realOnlyOutputCount(
-                frameGenerationActive: self.isFrameGenerationActive)
+                frameGenerationActive: generationActive)
             for _ in 0..<count {
                 self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
             }
@@ -527,8 +530,9 @@ final class RenderView: NSView {
                     self.lock.lock()
                     let readyDepth = self.ready.count
                     let tooMany = self.preRenderInFlight >= 2
+                    let generationActive = self.isFrameGenerationActive
                     self.lock.unlock()
-                    let maxReadyDepth = self.isFrameGenerationActive ? 2 : 1
+                    let maxReadyDepth = generationActive ? 2 : 1
                     guard readyDepth < maxReadyDepth, !tooMany else { return }
                     let poolFormat: MTLPixelFormat = .rgba16Float
                     guard self.readyPool.ensure(width: out.width, height: out.height,
@@ -581,8 +585,9 @@ final class RenderView: NSView {
                     if self.renderStop { self.lock.unlock(); stop = true; return }
                     let low = self.lowLatency
                     let paused = self.renderingPaused
+                    let generationActive = self.isFrameGenerationActive
                     self.lock.unlock()
-                    guard low, !paused, !self.isFrameGenerationActive else { return }
+                    guard low, !paused, !generationActive else { return }
                     self.presentReadyLoop()
                 }
                 if stop { return }

```

# Frame Generation 调度修复与 SDR 封板报告

日期：2026-11-30  
基线：`d25cda2`（Clear 4K 着色器未改）  
提交：`2d8fe2f` `fix: restore frame-generation pre-render depth`  
状态：已提交；PNG 清理已包含在同一提交中

## 修复

1. **黑屏根因**
   - `Sources/PS5Stream/Renderer.swift` 的 `preRender` 门禁恢复为：
     - `tooMany = preRenderInFlight >= 2`
     - `maxReadyDepth = isFrameGenerationActive ? 2 : 1`
   - 这避免了启动初期或关闭帧生成时 `maxReadyDepth == 0` 导致 `preRender` 永不执行的黑屏，同时保留 3 槽 `ReadyTexturePool` 中 1 个槽位给正在渲染/上屏的帧。

2. **忙时覆盖丢帧**
   - `Sources/PS5Stream/FrameInterpolator.swift`
   - `busy == true` 且 `queuedFrame` 已存在时，不再静默覆盖旧帧；旧帧通过 `onRealOnly` 连发两次，更新 `previousBuffer`/时间戳，然后排队新帧。
   - 新增 `queuedPrevious`，在 `finish` 处理排队帧前恢复 old previous 状态。
   - `lumaSAD` 从 `12×12` 降为 `6×6`。

3. **单帧丢包熔断**
   - `Sources/FramePlanning/FrameGenerationPlan.swift`：`maximumInputGap` 从 `0.050` 收紧为 `0.025`。
   - 新增 `testSingleDroppedFrameBypassesInterpolation`。

4. **高刷判断统一**
   - `Renderer.isFrameGenerationActive` 统一用于 `displayLinkTick`、`submit`、`enqueue`、`preRender` 与 HUD。
   - 60Hz 屏幕自动回到低延迟直通路径。

5. **仓库清理**
   - 从 Git 跟踪移除 `.omp/report/2026-11-30/` 下 11 张 PNG；保留 `.md`/`.log`。

## 实测

### 关闭 Frame Gen（真实 PS5 SDR）

- 启动命令：`--host 192.168.5.224 --windowed --seconds 12`
- 结果：正常出图，`native 1080p60 SDR · Clear 4K`，`60 FPS`
- `GPU 1.39–1.84 ms`，`latency P50 2 ms`，无黑屏。

### 开启 Frame Gen（真实 PS5 SDR）

- 启动命令：`--host 192.168.5.224 --windowed --seconds 22`
- 结果：正常出图，无黑屏；输出 `117–120 FPS`，没有 `111 FPS` 样本
- 稳态多数为 `119–120 FPS`；启动初期有 `117/118` 预热样本
- `GPU 1.84–2.12 ms`，`latency P50 36–49 ms`
- `skipped 0–3`，`queue peak 5–6`，`present gap 8.0–8.2/10.7–22.3 ms`

### 自动检查

- `swift test`：17 tests / 4 suites，全部通过
- `Tools/make-app.sh`：`build/PS5Stream.app` build 52，重签成功
- `git diff --check`：通过
- 提交前无旧 `PS5Stream` 测试进程；测试进程均已退出

## 完整 diff

以下为 `git show --format= --patch 2d8fe2f` 的完整输出。

```diff
diff --git a/.omp/report/2026-11-30/ane-probe/ane-400.png b/.omp/report/2026-11-30/ane-probe/ane-400.png
deleted file mode 100644
index f363576..0000000
Binary files a/.omp/report/2026-11-30/ane-probe/ane-400.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/ane-probe/bilinear-400.png b/.omp/report/2026-11-30/ane-probe/bilinear-400.png
deleted file mode 100644
index 77cec43..0000000
Binary files a/.omp/report/2026-11-30/ane-probe/bilinear-400.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/ane-probe/compare-400.png b/.omp/report/2026-11-30/ane-probe/compare-400.png
deleted file mode 100644
index cccae1f..0000000
Binary files a/.omp/report/2026-11-30/ane-probe/compare-400.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/frame-generation/real-120fps.png b/.omp/report/2026-11-30/frame-generation/real-120fps.png
deleted file mode 100644
index 06c2dc6..0000000
Binary files a/.omp/report/2026-11-30/frame-generation/real-120fps.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/vt-fi-probe/compare-400.png b/.omp/report/2026-11-30/vt-fi-probe/compare-400.png
deleted file mode 100644
index 3737d2a..0000000
Binary files a/.omp/report/2026-11-30/vt-fi-probe/compare-400.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/vt-fi-probe/fi-crop.png b/.omp/report/2026-11-30/vt-fi-probe/fi-crop.png
deleted file mode 100644
index b0aca0f..0000000
Binary files a/.omp/report/2026-11-30/vt-fi-probe/fi-crop.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/vt-fi-probe/fi.png b/.omp/report/2026-11-30/vt-fi-probe/fi.png
deleted file mode 100644
index 9a97b2b..0000000
Binary files a/.omp/report/2026-11-30/vt-fi-probe/fi.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/vt-fi-probe/next-crop.png b/.omp/report/2026-11-30/vt-fi-probe/next-crop.png
deleted file mode 100644
index 959f948..0000000
Binary files a/.omp/report/2026-11-30/vt-fi-probe/next-crop.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/vt-fi-probe/next.png b/.omp/report/2026-11-30/vt-fi-probe/next.png
deleted file mode 100644
index 2f86701..0000000
Binary files a/.omp/report/2026-11-30/vt-fi-probe/next.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/vt-fi-probe/prev-crop.png b/.omp/report/2026-11-30/vt-fi-probe/prev-crop.png
deleted file mode 100644
index d56b531..0000000
Binary files a/.omp/report/2026-11-30/vt-fi-probe/prev-crop.png and /dev/null differ
diff --git a/.omp/report/2026-11-30/vt-fi-probe/prev.png b/.omp/report/2026-11-30/vt-fi-probe/prev.png
deleted file mode 100644
index 8e50f0a..0000000
Binary files a/.omp/report/2026-11-30/vt-fi-probe/prev.png and /dev/null differ
diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
index 36aff90..d5f253a 100644
--- a/Sources/FramePlanning/FrameGenerationPlan.swift
+++ b/Sources/FramePlanning/FrameGenerationPlan.swift
@@ -8,7 +8,7 @@ import Foundation
 /// testable without an ANE.
 public struct FrameGenerationPlan {
     public static let minimumRefreshHz = 100.0
-    public static let maximumInputGap: CFTimeInterval = 0.050
+    public static let maximumInputGap: CFTimeInterval = 0.025
     public static let sceneCutThreshold = 0.15
 
     /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
index ace2d15..6720433 100644
--- a/Sources/PS5Stream/FrameInterpolator.swift
+++ b/Sources/PS5Stream/FrameInterpolator.swift
@@ -39,6 +39,7 @@ final class FrameInterpolator {
     private var lastPairLogAt: CFTimeInterval = 0
     private(set) var lastLatencyMs: Double = 0
     private var queuedFrame: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval, receivedAt: CFTimeInterval)?
+    private var queuedPrevious: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval)?
 
     private let width = 1920
     private let height = 1080
@@ -127,6 +128,18 @@ final class FrameInterpolator {
             return
         }
         if busy {
+            if let old = queuedFrame {
+                queuedPrevious = (old.buffer, old.pts, old.decodedAt)
+                previousBuffer = old.buffer
+                previousPTS = old.pts
+                lastDecodeAt = old.decodedAt
+                queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
+                lock.unlock()
+                // Emit the displaced source twice so its two downstream beats are not lost.
+                onRealOnly?(old.buffer, old.pts, old.receivedAt)
+                onRealOnly?(old.buffer, old.pts, old.receivedAt)
+                return
+            }
             queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
             lock.unlock()
             return
@@ -147,6 +160,7 @@ final class FrameInterpolator {
         active = false
         busy = false
         queuedFrame = nil
+        queuedPrevious = nil
         generation += 1
         previousBuffer = nil
         previousPTS = nil
@@ -272,6 +286,12 @@ final class FrameInterpolator {
         if generation == self.generation {
             busy = false
             if let queuedFrame {
+                if let queuedPrevious {
+                    previousBuffer = queuedPrevious.buffer
+                    previousPTS = queuedPrevious.pts
+                    lastDecodeAt = queuedPrevious.decodedAt
+                    self.queuedPrevious = nil
+                }
                 next = queuedFrame
                 self.queuedFrame = nil
                 busy = true
@@ -400,7 +420,7 @@ final class FrameInterpolator {
               let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return 1 }
         let strideA = CVPixelBufferGetBytesPerRowOfPlane(a, 0)
         let strideB = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
-        let grid = 12
+        let grid = 6
         var sum = 0
         for gy in 0..<grid {
             let y = min(height - 1, gy * height / grid)
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 5641d19..36de2fa 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -177,7 +177,10 @@ final class RenderView: NSView {
     /// only the newest one threw away the first of every pair; a short queue shows both on
     /// successive refreshes instead. Capped so a slow display can't build up latency.
     private var pending: [QueuedFrame] = []
-    private var queueLimit: Int { frameGeneration ? 6 : 3 }
+    private var isFrameGenerationActive: Bool {
+        FrameGenerationPlan.isActive(enabled: frameGeneration, refreshHz: cachedMaxFPS)
+    }
+    private var queueLimit: Int { isFrameGenerationActive ? 6 : 3 }
     private var ready: [ReadyFrame] = []
     private let readyPool: ReadyTexturePool
     private let preRenderWake = DispatchSemaphore(value: 0)
@@ -518,7 +521,8 @@ final class RenderView: NSView {
                     let readyDepth = self.ready.count
                     let tooMany = self.preRenderInFlight >= 2
                     self.lock.unlock()
-                    guard readyDepth < 2, !tooMany else { return }
+                    let maxReadyDepth = self.isFrameGenerationActive ? 2 : 1
+                    guard readyDepth < maxReadyDepth, !tooMany else { return }
                     let poolFormat: MTLPixelFormat = .rgba16Float
                     guard self.readyPool.ensure(width: out.width, height: out.height,
                                                 format: poolFormat),
@@ -571,7 +575,7 @@ final class RenderView: NSView {
                     let low = self.lowLatency
                     let paused = self.renderingPaused
                     self.lock.unlock()
-                    guard low, !paused, !self.frameGeneration else { return }
+                    guard low, !paused, !self.isFrameGenerationActive else { return }
                     self.presentReadyLoop()
                 }
                 if stop { return }
@@ -584,7 +588,7 @@ final class RenderView: NSView {
             var finished = false
             autoreleasepool {
                 lock.lock()
-                guard lowLatency, !renderingPaused, !frameGeneration, !ready.isEmpty else {
+                guard lowLatency, !renderingPaused, !isFrameGenerationActive, !ready.isEmpty else {
                     lock.unlock()
                     finished = true
                     return
@@ -787,11 +791,11 @@ final class RenderView: NSView {
                                        duration: CFTimeInterval) {
         lock.lock()
         guard !renderStop, !renderingPaused, cachedHasWindow else { lock.unlock(); return }
-        guard !lowLatency || frameGeneration else { lock.unlock(); return }
+        guard !lowLatency || isFrameGenerationActive else { lock.unlock(); return }
         // Native playback shows one picture per 60 Hz source interval, even on a 120 Hz panel.
         // Pacing reads only the display link's target clock: the present blit after the fact can
         // no longer steal the next beat.
-        let interval = frameGeneration
+        let interval = isFrameGenerationActive
             ? FrameGenerationPlan.frameGenerationInterval(refreshHz: cachedMaxFPS)
             : max(1.0 / 60.0, duration)
         if !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: interval) {
@@ -1043,7 +1047,7 @@ final class RenderView: NSView {
                                decodedAt: decodeAt)
         Stage0Trace.shared.received(trace.receivedAt)
         lock.lock()
-        let useInterpolation = frameGeneration && cachedMaxFPS >= FrameGenerationPlan.minimumRefreshHz - 0.5
+        let useInterpolation = isFrameGenerationActive
         lock.unlock()
         if useInterpolation, frameInterpolator.canAccept(pixelBuffer) {
             frameInterpolator.submit(pixelBuffer, decodedAt: decodeAt,
@@ -1089,7 +1093,7 @@ final class RenderView: NSView {
         realAgeSamples.append((now - decodeAt) * 1000)
         if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
         pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
-        while pending.count + ready.count > (frameGeneration ? 6 : 3) {
+        while pending.count + ready.count > (isFrameGenerationActive ? 6 : 3) {
             if pending.count > 1 {
                 pending.removeFirst()
                 dropped += 1
@@ -1841,9 +1845,7 @@ final class RenderView: NSView {
             upscaleName = "Off · Catmull \(out.0)×\(out.1)"
         }
         let hdr = hdrActive
-        let frameGenActive = frameGeneration
-            && cachedMaxFPS >= FrameGenerationPlan.minimumRefreshHz - 0.5
-            && !hdrActive
+        let frameGenActive = isFrameGenerationActive && !hdrActive
         let fiMs = frameGenActive ? frameInterpolator.currentLatencyMs() : 0
         let pacerHoldNow = pacerHolds
         let pacerHoldDelta = pacerHoldNow - lastPacerHoldSample
diff --git a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
index f2f2dfa..66e6b27 100644
--- a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
@@ -30,6 +30,12 @@ final class FrameGenerationPlanTests: XCTestCase {
                                                             sad: 0.01))
     }
 
+    func testSingleDroppedFrameBypassesInterpolation() {
+        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                             current: 1.0333,
+                                                             sad: 0.01))
+    }
+
     func testPacketLossBypassesInterpolation() {
         XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                              current: 1.080,

```

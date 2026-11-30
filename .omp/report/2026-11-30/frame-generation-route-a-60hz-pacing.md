# Frame Generation 路线 A：60Hz 节拍修复与封板报告

日期：2026-11-30  
基线：`d25cda2`（Clear 4K 着色器未改）  
上一提交：`2d8fe2f`  
当前提交：`e335162` `fix: keep 60 Hz and frame-generation beats stable`  
状态：已提交；报告未纳入提交

## 结论

- 采用路线 A：修复默认 60 fps VSync 的零容差跳拍，放宽正常 Wi-Fi 抖动熔断，接受 Apple `VTFrameProcessor` 在极高码率瞬间的 `114–120 FPS` 上限。
- 真实 PS5 SDR 关闭插帧：`58–61 FPS`，没有 `56 FPS`，无黑屏；`GPU 1.5–1.9 ms`，`P50 2 ms`。
- 真实 PS5 SDR 开启插帧：`115–120 FPS`，无 `80+ FPS`，无黑屏；高码率 `19–26 Mbit/s`，`FI 13.9–14.2 ms`。
- `VTOpticalFlowConfiguration` 实测 `19.60–31.79 ms`，不接入；`VTLowLatencyFrameInterpolationConfiguration` 没有 `qualityPrioritization` 可调。

## 修改

1. **60 Hz VSync 容差**
   - `FrameGenerationPlan.normalVSyncInterval = 0.85 / 60.0`。
   - `Renderer.displayLinkTick` 的非插帧路径改用该值，避免显示链路目标时间戳微秒级抖动导致整拍丢弃。
   - 新增 `testNormalVSyncIntervalAllowsSixtyHertzJitter`。

2. **输入丢帧熔断**
   - `FrameGenerationPlan.maximumInputGap` 从 `0.025` 调整为 `0.035`。
   - 正常 `25–27 ms` 的 Wi-Fi 抖动不再被误判为丢帧。
   - 测试覆盖：`33.3 ms` 仍插值，`40 ms` 熔断。

3. **真实帧双拍与队列**
   - `FrameGenerationPlan.realOnlyOutputCount`：Frame Gen 激活 2，关闭 1。
   - `FrameGenerationPlan.queueLimit`：激活 8，关闭 3。
   - 队列溢出只移除最旧 `pending`；没有 pending 时丢弃新入帧，不再删除已生成的 `ready` 帧。
   - `FrameInterpolator` 忙时只发一次 `onRealOnly`，由 Renderer 统一扩拍，避免重复成 4 拍。

## 实测

### 关闭 Frame Gen

- 真实 PS5 SDR，高码率：
  - `in/shown 58–61 FPS`
  - 无 `56 FPS`、无黑屏
  - `GPU 1.5–1.9 ms`
  - `P50 2 ms`
  - `present gap 15.4–17.6/22.7–28.5 ms`

### 开启 Frame Gen

- 真实 PS5 SDR，`19–26 Mbit/s`：
  - `in 115–121 FPS`
  - `shown 115–120 FPS`
  - 无 `80+ FPS`
  - 无黑屏
  - `GPU 1.71–2.13 ms`
  - `FI 13.75–14.20 ms`
  - `queue peak 4–7`

## 检查

- `swift test`：通过
- `Tools/make-app.sh`：`build/PS5Stream.app` build 53
- `git diff --check`：通过
- 本轮测试进程已退出；无我启动的 `PS5Stream` 残留

## 完整 diff

以下为提交 `e335162` 的完整 diff。

```diff
diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
index d5f253a..dfd6860 100644
--- a/Sources/FramePlanning/FrameGenerationPlan.swift
+++ b/Sources/FramePlanning/FrameGenerationPlan.swift
@@ -8,7 +8,7 @@ import Foundation
 /// testable without an ANE.
 public struct FrameGenerationPlan {
     public static let minimumRefreshHz = 100.0
-    public static let maximumInputGap: CFTimeInterval = 0.025
+    public static let maximumInputGap: CFTimeInterval = 0.035
     public static let sceneCutThreshold = 0.15
 
     /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
@@ -16,10 +16,24 @@ public struct FrameGenerationPlan {
     /// at the same target timestamp (0 ms).
     public static let frameGenerationBeatAllowance = 0.85
 
+    /// Default 60 fps VSync uses the same jitter allowance as frame generation. A raw
+    /// 16.6667 ms floor drops a whole beat when the display link target is microseconds short.
+    public static let normalVSyncInterval: CFTimeInterval = frameGenerationBeatAllowance / 60.0
+
     public static func isActive(enabled: Bool, refreshHz: Double) -> Bool {
         enabled && refreshHz >= minimumRefreshHz - 0.5
     }
 
+    /// A real-only source frame must fill every display beat of its source interval.
+    public static func realOnlyOutputCount(frameGenerationActive: Bool) -> Int {
+        frameGenerationActive ? 2 : 1
+    }
+
+    /// The double-beat pipeline needs room for generated pairs without dropping them.
+    public static func queueLimit(frameGenerationActive: Bool) -> Int {
+        frameGenerationActive ? 8 : 3
+    }
+
     public static func midpoint(previous: CFTimeInterval, current: CFTimeInterval) -> CFTimeInterval {
         (previous + current) * 0.5
     }
diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
index 6720433..53c5939 100644
--- a/Sources/PS5Stream/FrameInterpolator.swift
+++ b/Sources/PS5Stream/FrameInterpolator.swift
@@ -135,8 +135,7 @@ final class FrameInterpolator {
                 lastDecodeAt = old.decodedAt
                 queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
                 lock.unlock()
-                // Emit the displaced source twice so its two downstream beats are not lost.
-                onRealOnly?(old.buffer, old.pts, old.receivedAt)
+                // Renderer expands this real frame to every display beat it owes.
                 onRealOnly?(old.buffer, old.pts, old.receivedAt)
                 return
             }
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 36de2fa..789ff4e 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -180,7 +180,9 @@ final class RenderView: NSView {
     private var isFrameGenerationActive: Bool {
         FrameGenerationPlan.isActive(enabled: frameGeneration, refreshHz: cachedMaxFPS)
     }
-    private var queueLimit: Int { isFrameGenerationActive ? 6 : 3 }
+    private var queueLimit: Int {
+        FrameGenerationPlan.queueLimit(frameGenerationActive: isFrameGenerationActive)
+    }
     private var ready: [ReadyFrame] = []
     private let readyPool: ReadyTexturePool
     private let preRenderWake = DispatchSemaphore(value: 0)
@@ -303,8 +305,13 @@ final class RenderView: NSView {
             self?.enqueueInterpolated(output)
         }
         frameInterpolator.onRealOnly = { [weak self] pixelBuffer, pts, receivedAt in
+            guard let self else { return }
             let trace = FrameTrace(receivedAt: receivedAt, decodedAt: pts.seconds)
-            self?.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
+            let count = FrameGenerationPlan.realOnlyOutputCount(
+                frameGenerationActive: self.isFrameGenerationActive)
+            for _ in 0..<count {
+                self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
+            }
         }
         if frameGeneration { _ = frameInterpolator.start() }
         let cacheAttributes: [CFString: Any] = [
@@ -797,7 +804,7 @@ final class RenderView: NSView {
         // no longer steal the next beat.
         let interval = isFrameGenerationActive
             ? FrameGenerationPlan.frameGenerationInterval(refreshHz: cachedMaxFPS)
-            : max(1.0 / 60.0, duration)
+            : FrameGenerationPlan.normalVSyncInterval
         if !presentationGate.canPresent(targetAt: targetAt, minFrameInterval: interval) {
             if nativeDrainBeats > 0 {
                 nativeDrainBeats -= 1
@@ -1092,19 +1099,20 @@ final class RenderView: NSView {
         frameGapSince = now
         realAgeSamples.append((now - decodeAt) * 1000)
         if realAgeSamples.count > 240 { realAgeSamples.removeFirst() }
-        pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
-        while pending.count + ready.count > (isFrameGenerationActive ? 6 : 3) {
-            if pending.count > 1 {
+        while pending.count + ready.count >= queueLimit {
+            if !pending.isEmpty {
                 pending.removeFirst()
                 dropped += 1
-            } else if let old = ready.first {
-                ready.removeFirst()
-                releaseSlot(old.slot)
-                dropped += 1
             } else {
+                // Every pool slot is already generated; drop this new source frame rather than
+                // deleting work that is ready to present.
+                dropped += 1
                 break
             }
         }
+        if pending.count + ready.count < queueLimit {
+            pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
+        }
         queuePeak = max(queuePeak, pending.count + ready.count)
         preRenderWake.signal()
         received += 1
diff --git a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
index 66e6b27..08c0c5f 100644
--- a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
@@ -24,17 +24,35 @@ final class FrameGenerationPlanTests: XCTestCase {
                           FrameGenerationPlan.outputInterval(refreshHz: 120))
     }
 
+    func testNormalVSyncIntervalAllowsSixtyHertzJitter() {
+        XCTAssertEqual(FrameGenerationPlan.normalVSyncInterval,
+                       0.85 / 60.0, accuracy: 1e-12)
+    }
+
     func testNormalStaticGapInterpolates() {
         XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                             current: 1.016,
                                                             sad: 0.01))
     }
 
-    func testSingleDroppedFrameBypassesInterpolation() {
+    func testNormalJitterWithin35msStillInterpolates() {
+        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                            current: 1.0333,
+                                                            sad: 0.01))
+    }
+
+    func testFortyMsGapBypassesInterpolation() {
         XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
-                                                             current: 1.0333,
+                                                             current: 1.040,
                                                              sad: 0.01))
     }
+    func testRealOnlyFramesKeepTheDisplayBeat() {
+        XCTAssertEqual(FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive: true), 2)
+        XCTAssertEqual(FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive: false), 1)
+        XCTAssertEqual(FrameGenerationPlan.queueLimit(frameGenerationActive: true), 8)
+        XCTAssertEqual(FrameGenerationPlan.queueLimit(frameGenerationActive: false), 3)
+    }
+
 
     func testPacketLossBypassesInterpolation() {
         XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,

```

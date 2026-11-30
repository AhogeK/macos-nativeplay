# Frame Generation 吞吐探针与调度修复报告

日期：2026-11-30  
基线：`d25cda2`（Clear 4K 着色器未改）  
当前 HEAD：`2d8fe2f`  
状态：工作区有未提交调度改动；未 commit

## 结论

- `VTOpticalFlowConfiguration` **不能**替换现有 `VTLowLatencyFrameInterpolation`：1080p `.normal` 实测中位 `22.67 ms`，540p `.normal` `19.60 ms`，均超过 `5 ms` 门槛。
- 因此没有实现 Step 2 的“硬件光流 + Metal 双向 Warp”；该路径在当前硬件/系统上没有吞吐优势。
- Step 3 的调度修复已完成：
  - Frame Gen 激活时真实帧通过 `onRealOnly` 成对输出 2 拍；
  - `queueLimit` 提到 8；
  - 队列溢出只丢最旧 `pending` 或新入帧，不再删已生成的 `ready` 帧；
  - `FrameInterpolator` 忙时只发一次回调，由 Renderer 统一扩拍，避免 4 拍。
- 真实 PS5 高码率 SDR 测试没有黑屏，未再出现 `80+ FPS`；但输出为 `114–120 FPS`，仍未稳定在 `119–120`，吞吐瓶颈仍在 `VTFrameProcessor`。

## Step 1 光流探针

探针路径：`/tmp/vt-of-probe/probe.swift`（已按清理要求删除）  
结果日志：`/tmp/vt-of-probe/result.txt`（已按清理要求删除）

| 配置 | 中位耗时 | P95 |
|---|---:|---:|
| 1920×1080 `.normal` | 22.67 ms | 26.25 ms |
| 1920×1080 `.quality` | 31.79 ms | 36.26 ms |
| 960×540 `.normal` | 19.60 ms | 22.67 ms |
| 960×540 `.quality` | 26.90 ms | 31.43 ms |

补充：

- `VTOpticalFlowConfiguration` 只有 `.normal` / `.quality`，没有 `.low`。
- `VTLowLatencyFrameInterpolationConfiguration` 没有 `qualityPrioritization` 可调。
- 光流输出为 `240×135`、像素格式 `2C0h`；输入支持 10-bit `x420`，SDR 的 8-bit `420v` 还需要额外转换。

## Step 3 调度改动

### 真实帧双拍

- `Sources/FramePlanning/FrameGenerationPlan.swift`
  - 新增 `realOnlyOutputCount(frameGenerationActive:)`：激活 2，关闭 1。
  - 新增 `queueLimit(frameGenerationActive:)`：激活 8，关闭 3。
- `Sources/PS5Stream/Renderer.swift`
  - `queueLimit` 改用上述策略。
  - `onRealOnly` 按 `realOnlyOutputCount` 连续入队 1/2 帧。
  - 溢出策略：`while pending + ready >= queueLimit` 时优先移除最旧 `pending`；若 `pending` 为空则丢弃新入帧，绝不再删除已生成的 `ready` 帧。
- `Sources/PS5Stream/FrameInterpolator.swift`
  - 忙时 displaced frame 只发一次 `onRealOnly`；由 Renderer 统一扩拍，避免重复两拍变成四拍。
- 新增测试 `testRealOnlyFramesKeepTheDisplayBeat`，验证 2/1 拍与 8/3 队列上限。

## 实测

### Frame Gen 关闭

- 真实 PS5 SDR：正常出图，`60 FPS`，`GPU 1.40 ms`，`P50 2 ms`，无黑屏。

### Frame Gen 开启

- 真实 PS5 SDR，高码率 `20–36 Mbit/s`：
  - `in 115–121 FPS`
  - `shown 114–120 FPS`
  - 无 `80+ FPS` 样本
  - 无黑屏
  - `GPU 1.59–2.07 ms`
  - `FI 13.75–18.11 ms`
  - `queue peak 5–8`
- 仍未达到稳定 `119–120`：输入帧间隔 `16–27 ms`，`VTFrameProcessor` 串行耗时仍接近或超过 `16.67 ms` 源帧预算。

### 检查

- `swift test`：全部通过
- `Tools/make-app.sh`：`build/PS5Stream.app` build 53，重签成功
- `git diff --check`：通过
- 本轮测试启动的 `PS5Stream` 已退出；当前仅保留你自己启动的 `--no-hdr` 实例
- `/tmp/vt-of-probe` 及测试日志已删除

## 完整 diff

以下为当前工作区相对 HEAD `2d8fe2f` 的完整 diff。

```diff
diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
index d5f253a..e1f9252 100644
--- a/Sources/FramePlanning/FrameGenerationPlan.swift
+++ b/Sources/FramePlanning/FrameGenerationPlan.swift
@@ -20,6 +20,16 @@ public struct FrameGenerationPlan {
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
index 36de2fa..bf81e15 100644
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
index 66e6b27..8884974 100644
--- a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
@@ -35,6 +35,13 @@ final class FrameGenerationPlanTests: XCTestCase {
                                                              current: 1.0333,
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

# 3ad504d 插帧止血修复：总结与完整代码 Diff

日期：2026-12-01 · 状态：未提交、未推送；当前工作树基于 `3ad504d`

## 1. 目标与边界

用户明确要求：不回滚，保留 HDR 插帧能力，按工程方式修根因。

本次修复只处理第一步止血：

1. 恢复 `e335162` 的插帧调度基线，消除 SDR/HDR 开插帧时的低 SAD 静/动切换抖动。
2. 让 HDR 上采样成为 VT 输出的纯函数，删除用未运动补偿的 `previousRaw/currentRaw` 覆盖插值像素的逻辑。
3. 删除交错色度 Cb/Cr 互混的邻域平滑。
4. 把 HDR 源转换从 `FrameInterpolator.lock` 和解码线程移出。
5. 修复 review 发现的 stale generation 写回风险。

未做：

- 未改 `Renderer.swift` 的 Native HDR 基线。
- 未做 GPU compute 化。
- 未修正 proxy buffer 的 PQ transfer attachment 语义。
- 未提交、未推送。

## 2. 根因与改动对应

### 2.1 公共延迟：静/动模式切换

`3ad504d` 在 `FrameGenerationPlan.shouldInterpolate` 加了 `sad >= 0.002` 下限。低 SAD 时走 `onRealOnly` 重复帧，高 SAD 时进入 VT 插帧；视角微动时 `sad` 在阈值附近反复横跳，输出节奏与队列深度抖动，`lowLatency` / `vsync` 无法绕过前端 VT 配对与队列。

改动：

- 删除 `minimumMotionThreshold`。
- `shouldInterpolate` 恢复为仅判断时间间隙与 `sad <= sceneCutThreshold`。

### 2.2 HDR 运动断层：raw 静态均值混合

`upshiftPerceptualProxyLumaWithRawToP010` 与 chroma 版本用同一坐标下的 `previousRaw/currentRaw` 差值判断是否丢弃 VT 像素：

- `delta <= 4`：直接填 `(prev + curr) / 2`。
- `4 < delta < 20`：与 VT 结果线性混合。

这与 VT 的运动补偿几何不一致。镜头转动时，低对比度物体内部可能被钉在原地静态均值，边缘却采用 VT 补偿像素，形成断层/重影。

改动：

- `upshiftPerceptualProxyToP010(src:to:)` 改为纯函数。
- luma 仅用 inverse perceptual LUT。
- chroma 仅用 `code8 << 8` 零扩展。
- 删除 `previousRawBuffer`、`blendedCode`、`nativeMeanCode`、`codeDelta`、raw luma/chroma 平滑函数。

### 2.3 Cb/Cr 互混

Plane 1 是 `Cb, Cr, Cb, Cr...` 交错布局，同分量水平邻居步长是 `±2`。旧代码用 `x ± 1` 做邻域平均，低饱和度区域会把 Cb 与 Cr 求均值。

改动：

- 删除该邻域平滑路径。
- 现在色度逐样本独立零扩展，不存在跨分量平均。

### 2.4 锁内像素转换与 stale generation

`busy` 分支过去持 `self.lock` 调用 `adaptSourceLocked`，HDR 下会做整帧 CPU 转换，阻塞解码线程。`finish()` 的 promoted previous 写回也可能在 stop/reset 后发生。

改动：

- `busy` 分支只保存原始 buffer 和时间戳。
- `finish()` 在解锁后做 promoted previous 的格式转换，写回前再次检查 generation。
- `adaptSource` 恢复正确边界：SDR 420v 直接返回，只短暂持锁快照 `sourcePool`，分配与转换在锁外。

## 3. 测试与验证

TDD 顺序：

1. RED：改写 `upshiftPerceptualProxyToP010(src:to:)` 调用，scoped tests 因 API 缺失失败。
2. RED：新增 low-SAD 应继续插值的断言，旧实现失败。
3. 实现修复。
4. GREEN：scoped tests 通过。
5. 全量验证：

```text
swift test          -> passed
git diff --check    -> clean
Tools/make-app.sh   -> built build/PS5Stream.app, build 58
```

已知 warning 均为既有问题：Stage0Trace/Renderer capture warning、Homebrew 静态库 macOS 版本 linker warning。

## 4. Review 结果

两轮独立 review：

- Logic review 发现 `finish()` stale generation 写回风险；已用二次 generation 判断修复，复审无剩余 correctness/concurrency finding。
- Style review 发现死 helper、重复测试、命名/注释过时和空行问题；已清理并复审通过。
- 最后删除了 review 认为 tautological 的 generation helper/test，保留 inline generation 判断。

## 5. 仍需实机验证与后续工作

实机验证：

- SDR + Frame generation：确认操作延迟 P50/P95 是否回落。
- HDR + Frame generation：快速转动视角，确认断层/重影是否消失。
- Low latency / VSync 切换：确认 frame generation 开启时的预期行为。

第二步候选：

- GPU compute 化 10↔8 bit 转换。
- proxy buffer 去掉/替换 PQ transfer attachment。
- 若 p95 仍高，再把 upshift 移出 VT completion 关键路径。
- 独立修复 Native HDR baseline 的 copy dithering / chromaBicubic / WindowServer 拉伸问题。

## 6. 完整代码 Diff

以下包含当前工作树相对 `3ad504d` 的完整代码/测试 diff。已包含补充的 `previousBuffer === previousToAdapt` 指针一致性竞态守卫。

````text
 Sources/FramePlanning/FrameGenerationPlan.swift    |   6 +-
 Sources/FramePlanning/FrameGenerationSource.swift  | 241 +--------------------
 Sources/PS5Stream/FrameInterpolator.swift          |  70 ++----
 .../FrameGenerationPlanTests.swift                 |  10 +-
 .../FrameGenerationSourceTests.swift               | 186 ++--------------
 5 files changed, 51 insertions(+), 462 deletions(-)

````diff
diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
index 48b87e4..15052ea 100644
--- a/Sources/FramePlanning/FrameGenerationPlan.swift
+++ b/Sources/FramePlanning/FrameGenerationPlan.swift
@@ -11,10 +11,6 @@ public struct FrameGenerationPlan {
     public static let maximumInputGap: CFTimeInterval = 0.035
     public static let sceneCutThreshold = 0.15
 
-    /// Mean luma SAD below 0.2% is a static or nearly static picture. Those frames must stay
-    /// on native decoded frames, especially in HDR where an 8-bit PQ proxy can flash on text.
-    public static let minimumMotionThreshold = 0.002
-
     /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
     /// 120 Hz beat lets an 8.31–8.34 ms tick through while still rejecting a duplicate present
     /// at the same target timestamp (0 ms).
@@ -64,6 +60,6 @@ public struct FrameGenerationPlan {
                                          sad: Double) -> Bool {
         guard current > previous else { return false }
         guard current - previous <= maximumInputGap else { return false }
-        return sad >= minimumMotionThreshold && sad <= sceneCutThreshold
+        return sad <= sceneCutThreshold
     }
 }
diff --git a/Sources/FramePlanning/FrameGenerationSource.swift b/Sources/FramePlanning/FrameGenerationSource.swift
index b9b01b8..667d34a 100644
--- a/Sources/FramePlanning/FrameGenerationSource.swift
+++ b/Sources/FramePlanning/FrameGenerationSource.swift
@@ -140,13 +140,9 @@ public enum FrameGenerationSource {
         return true
     }
 
-    /// 8-bit proxy `420v` → 10-bit `x420`. When both native `x420` neighbours are available,
-    /// static pixels are restored from their exact 10-bit mean and motion pixels use the inverse
-    /// perceptual LUT with edge-preserving dequantization. Without both native frames this falls
-    /// back to the inverse LUT for luma and `code8 << 8` for chroma.
+    /// 8-bit proxy `420v` → 10-bit `x420`. Reconstruction is a pure function of the VT output:
+    /// luma uses the inverse perceptual LUT and chroma is zero-extended.
     public static func upshiftPerceptualProxyToP010(src: CVPixelBuffer,
-                                                    previousRaw: CVPixelBuffer?,
-                                                    currentRaw: CVPixelBuffer?,
                                                     to dst: CVPixelBuffer) -> Bool {
         guard CVPixelBufferGetWidth(src) == CVPixelBufferGetWidth(dst),
               CVPixelBufferGetHeight(src) == CVPixelBufferGetHeight(dst),
@@ -154,8 +150,6 @@ public enum FrameGenerationSource {
               UInt32(CVPixelBufferGetPixelFormatType(dst)) == tenBit420v else { return false }
         let width = CVPixelBufferGetWidth(src)
         let height = CVPixelBufferGetHeight(src)
-        let rawReady = tenBit420Available(previousRaw, width: width, height: height)
-            && tenBit420Available(currentRaw, width: width, height: height)
 
         CVPixelBufferLockBaseAddress(src, .readOnly)
         CVPixelBufferLockBaseAddress(dst, [])
@@ -168,37 +162,6 @@ public enum FrameGenerationSource {
               let srcChroma = CVPixelBufferGetBaseAddressOfPlane(src, 1),
               let dstChroma = CVPixelBufferGetBaseAddressOfPlane(dst, 1) else { return false }
 
-        if rawReady, let previousRaw, let currentRaw {
-            let lockCurrent = previousRaw !== currentRaw
-            CVPixelBufferLockBaseAddress(previousRaw, .readOnly)
-            if lockCurrent { CVPixelBufferLockBaseAddress(currentRaw, .readOnly) }
-            defer {
-                if lockCurrent { CVPixelBufferUnlockBaseAddress(currentRaw, .readOnly) }
-                CVPixelBufferUnlockBaseAddress(previousRaw, .readOnly)
-            }
-            guard let previousLuma = CVPixelBufferGetBaseAddressOfPlane(previousRaw, 0),
-                  let currentLuma = CVPixelBufferGetBaseAddressOfPlane(currentRaw, 0),
-                  let previousChroma = CVPixelBufferGetBaseAddressOfPlane(previousRaw, 1),
-                  let currentChroma = CVPixelBufferGetBaseAddressOfPlane(currentRaw, 1) else { return false }
-            let lumaOK = upshiftPerceptualProxyLumaWithRawToP010(
-                src: srcLuma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 0),
-                previousRaw: previousLuma,
-                previousRawStride: CVPixelBufferGetBytesPerRowOfPlane(previousRaw, 0),
-                currentRaw: currentLuma,
-                currentRawStride: CVPixelBufferGetBytesPerRowOfPlane(currentRaw, 0),
-                dst: dstLuma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 0),
-                width: width, height: height)
-            let chromaOK = upshiftPerceptualProxyChromaToP010(
-                src: srcChroma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 1),
-                previousRaw: previousChroma,
-                previousRawStride: CVPixelBufferGetBytesPerRowOfPlane(previousRaw, 1),
-                currentRaw: currentChroma,
-                currentRawStride: CVPixelBufferGetBytesPerRowOfPlane(currentRaw, 1),
-                dst: dstChroma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 1),
-                width: width, height: height / 2)
-            return lumaOK && chromaOK
-        }
-
         let lumaOK = upshiftPerceptualProxyLumaToP010(
             src: srcLuma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 0),
             dst: dstLuma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 0),
@@ -210,206 +173,6 @@ public enum FrameGenerationSource {
         return lumaOK && chromaOK
     }
 
-    private static func tenBit420Available(_ buffer: CVPixelBuffer?, width: Int, height: Int) -> Bool {
-        guard let buffer,
-              UInt32(CVPixelBufferGetPixelFormatType(buffer)) == tenBit420v,
-              CVPixelBufferGetWidth(buffer) == width,
-              CVPixelBufferGetHeight(buffer) == height else { return false }
-        return CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) >= width * 2
-            && CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) >= width
-    }
-
-    private static func nativeMeanCode(_ previous: UInt16, _ current: UInt16) -> Int {
-        (Int(previous >> 6) + Int(current >> 6) + 1) / 2
-    }
-
-    private static func codeDelta(_ previous: UInt16, _ current: UInt16) -> Int {
-        let previousCode = previous >> 6
-        let currentCode = current >> 6
-        return previousCode > currentCode ? Int(previousCode - currentCode) : Int(currentCode - previousCode)
-    }
-
-    private static func blendedCode(nativeMean: Int, vtCode: Int, delta: Int) -> Int {
-        if delta <= 4 { return nativeMean }
-        if delta >= 20 { return vtCode }
-        let weight = delta - 4
-        return (nativeMean * (16 - weight) + vtCode * weight + 8) >> 4
-    }
-
-
-    private static func blendedSample(previous: UInt16, current: UInt16,
-                                      vtSample: UInt16) -> UInt16 {
-        let value = blendedCode(nativeMean: nativeMeanCode(previous, current),
-                                vtCode: Int(vtSample >> 6),
-                                delta: codeDelta(previous, current))
-        return UInt16(value << 6)
-    }
-
-
-    private static func upshiftPerceptualProxyLumaWithRawToP010(
-        src: UnsafeRawPointer, srcStride: Int,
-        previousRaw: UnsafeRawPointer, previousRawStride: Int,
-        currentRaw: UnsafeRawPointer, currentRawStride: Int,
-        dst: UnsafeMutableRawPointer, dstStride: Int,
-        width: Int, height: Int) -> Bool {
-        guard width > 0, height > 0,
-              srcStride >= width, dstStride >= width * 2,
-              previousRawStride >= width * 2, currentRawStride >= width * 2,
-              previousRawStride % 2 == 0, currentRawStride % 2 == 0 else { return false }
-        let table = perceptualProxyToPQ10BitTable()
-        let proxy = src.assumingMemoryBound(to: UInt8.self)
-        let previous = previousRaw.assumingMemoryBound(to: UInt16.self)
-        let current = currentRaw.assumingMemoryBound(to: UInt16.self)
-        let output = dst.assumingMemoryBound(to: UInt16.self)
-        let previousStride = previousRawStride / 2
-        let currentStride = currentRawStride / 2
-
-        func smoothedSample(_ x: Int, _ y: Int, _ centerSample: UInt16) -> UInt16 {
-            let centerCode = Int(centerSample >> 6)
-            var sum = centerCode
-            var count = 1
-            func include(_ code: Int) {
-                if abs(code - centerCode) <= 10 {
-                    sum += code
-                    count += 1
-                }
-            }
-            func includeProxy(_ px: Int, _ py: Int) {
-                let value = proxy[py * srcStride + px]
-                include(Int(table[Int(value)] >> 6))
-            }
-            if x > 0 { includeProxy(x - 1, y) }
-            if x + 1 < width { includeProxy(x + 1, y) }
-            if y > 0 { includeProxy(x, y - 1) }
-            if y + 1 < height { includeProxy(x, y + 1) }
-            return UInt16(((sum + count / 2) / count) << 6)
-        }
-
-        func resolvedSample(_ x: Int, _ y: Int, previous: UInt16,
-                            current: UInt16, vtSample: UInt16) -> UInt16 {
-            guard codeDelta(previous, current) > 4 else {
-                return UInt16(nativeMeanCode(previous, current) << 6)
-            }
-            let canSmooth = x > 0 && x + 1 < width && y > 0 && y + 1 < height
-            let vtResult = canSmooth ? smoothedSample(x, y, vtSample) : vtSample
-            return blendedSample(previous: previous, current: current, vtSample: vtResult)
-        }
-
-        for y in 0..<height {
-            let proxyRow = proxy.advanced(by: y * srcStride)
-            let previousRow = previous.advanced(by: y * previousStride)
-            let currentRow = current.advanced(by: y * currentStride)
-            let outputRow = output.advanced(by: y * (dstStride / 2))
-            var x = 0
-            while x + 16 <= width {
-                let bytes = UnsafeRawPointer(proxyRow.advanced(by: x))
-                    .loadUnaligned(as: SIMD16<UInt8>.self)
-                var converted = SIMD16<UInt16>(repeating: 0)
-                for lane in 0..<16 {
-                    let sampleX = x + lane
-                    converted[lane] = resolvedSample(
-                        sampleX, y,
-                        previous: previousRow[sampleX],
-                        current: currentRow[sampleX],
-                        vtSample: table[Int(bytes[lane])])
-                }
-                UnsafeMutableRawPointer(outputRow.advanced(by: x))
-                    .storeBytes(of: converted, as: SIMD16<UInt16>.self)
-                x += 16
-            }
-            while x < width {
-                outputRow[x] = resolvedSample(
-                    x, y,
-                    previous: previousRow[x],
-                    current: currentRow[x],
-                    vtSample: table[Int(proxyRow[x])])
-                x += 1
-            }
-        }
-        return true
-    }
-
-    private static func upshiftPerceptualProxyChromaToP010(
-        src: UnsafeRawPointer, srcStride: Int,
-        previousRaw: UnsafeRawPointer, previousRawStride: Int,
-        currentRaw: UnsafeRawPointer, currentRawStride: Int,
-        dst: UnsafeMutableRawPointer, dstStride: Int,
-        width: Int, height: Int) -> Bool {
-        guard width > 0, height > 0,
-              srcStride >= width, dstStride >= width * 2,
-              previousRawStride >= width * 2, currentRawStride >= width * 2,
-              previousRawStride % 2 == 0, currentRawStride % 2 == 0 else { return false }
-        let proxy = src.assumingMemoryBound(to: UInt8.self)
-        let previous = previousRaw.assumingMemoryBound(to: UInt16.self)
-        let current = currentRaw.assumingMemoryBound(to: UInt16.self)
-        let output = dst.assumingMemoryBound(to: UInt16.self)
-        let previousStride = previousRawStride / 2
-        let currentStride = currentRawStride / 2
-
-        func smoothedChromaCode(_ x: Int, _ y: Int, _ centerCode: Int) -> Int {
-            var sum = centerCode
-            var count = 1
-            func include(_ px: Int, _ py: Int) {
-                let code = Int(proxy[py * srcStride + px]) << 2
-                if abs(code - centerCode) <= 8 {
-                    sum += code
-                    count += 1
-                }
-            }
-            if x > 0 { include(x - 1, y) }
-            if x + 1 < width { include(x + 1, y) }
-            if y > 0 { include(x, y - 1) }
-            if y + 1 < height { include(x, y + 1) }
-            return (sum + count / 2) / count
-        }
-
-        func resolvedCode(_ x: Int, _ y: Int, previous: UInt16,
-                          current: UInt16, vtByte: UInt8) -> Int {
-            let delta = codeDelta(previous, current)
-            let nativeMean = nativeMeanCode(previous, current)
-            guard delta > 4 else { return nativeMean }
-            let vtCode = Int(vtByte) << 2
-            let canSmooth = x > 0 && x + 1 < width && y > 0 && y + 1 < height
-            let vtResult = canSmooth ? smoothedChromaCode(x, y, vtCode) : vtCode
-            return blendedCode(nativeMean: nativeMean, vtCode: vtResult, delta: delta)
-        }
-
-        for y in 0..<height {
-            let proxyRow = proxy.advanced(by: y * srcStride)
-            let previousRow = previous.advanced(by: y * previousStride)
-            let currentRow = current.advanced(by: y * currentStride)
-            let outputRow = output.advanced(by: y * (dstStride / 2))
-            var x = 0
-            while x + 16 <= width {
-                let bytes = UnsafeRawPointer(proxyRow.advanced(by: x))
-                    .loadUnaligned(as: SIMD16<UInt8>.self)
-                var converted = SIMD16<UInt16>(repeating: 0)
-                for lane in 0..<16 {
-                    let sampleX = x + lane
-                    let code = resolvedCode(
-                        sampleX, y,
-                        previous: previousRow[sampleX],
-                        current: currentRow[sampleX],
-                        vtByte: bytes[lane])
-                    converted[lane] = UInt16(code << 6)
-                }
-                UnsafeMutableRawPointer(outputRow.advanced(by: x))
-                    .storeBytes(of: converted, as: SIMD16<UInt16>.self)
-                x += 16
-            }
-            while x < width {
-                let code = resolvedCode(
-                    x, y,
-                    previous: previousRow[x],
-                    current: currentRow[x],
-                    vtByte: proxyRow[x])
-                outputRow[x] = UInt16(code << 6)
-                x += 1
-            }
-        }
-        return true
-    }
-
     /// 8-bit interleaved chroma → P010 chroma. `code8 << 8` restores legal 10-bit mid-grey
     /// 128 to `128 << 8 = 32768 = (512 << 6)`; the higher two bits are intentionally zero.
     public static func upshiftEightBitChromaToP010(src: UnsafeRawPointer, srcStride: Int,
diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
index cabbb96..e5d9267 100644
--- a/Sources/PS5Stream/FrameInterpolator.swift
+++ b/Sources/PS5Stream/FrameInterpolator.swift
@@ -34,7 +34,6 @@ final class FrameInterpolator {
     private var destinationPool: CVPixelBufferPool?
     private var hdrOutputPool: CVPixelBufferPool?
     private var previousBuffer: CVPixelBuffer?
-    private var previousRawBuffer: CVPixelBuffer?
     private var previousPTS: CMTime?
     private var lastDecodeAt: CFTimeInterval = 0
     private var busy = false
@@ -43,11 +42,9 @@ final class FrameInterpolator {
     private var lastPairLogAt: CFTimeInterval = 0
     private(set) var lastLatencyMs: Double = 0
 
-    private var staticBypass = 0
-    private var lastStaticLogAt: CFTimeInterval = 0
     private var lastAttachmentLogAt: CFTimeInterval = 0
     private var queuedFrame: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval, receivedAt: CFTimeInterval)?
-    private var queuedPrevious: (buffer: CVPixelBuffer, raw: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval)?
+    private var queuedPrevious: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval)?
 
     private let width = 1920
     private let height = 1080
@@ -113,7 +110,6 @@ final class FrameInterpolator {
         self.sourcePool = sourcePool
         self.destinationPool = destinationPool
         self.previousBuffer = nil
-        self.previousRawBuffer = nil
         self.previousPTS = nil
         self.lastDecodeAt = 0
         self.busy = false
@@ -137,10 +133,8 @@ final class FrameInterpolator {
         }
         if busy {
             if let old = queuedFrame {
-                let previousProxy = adaptSourceLocked(old.buffer) ?? old.buffer
-                queuedPrevious = (previousProxy, old.buffer, old.pts, old.decodedAt)
-                previousBuffer = previousProxy
-                previousRawBuffer = old.buffer
+                queuedPrevious = (old.buffer, old.pts, old.decodedAt)
+                previousBuffer = old.buffer
                 previousPTS = old.pts
                 lastDecodeAt = old.decodedAt
                 queuedFrame = (pixelBuffer, pts, decodedAt, receivedAt)
@@ -172,7 +166,6 @@ final class FrameInterpolator {
         queuedPrevious = nil
         generation += 1
         previousBuffer = nil
-        previousRawBuffer = nil
         previousPTS = nil
         lastDecodeAt = 0
         let processor = self.processor
@@ -189,7 +182,6 @@ final class FrameInterpolator {
     func reset() {
         lock.lock()
         previousBuffer = nil
-        previousRawBuffer = nil
         previousPTS = nil
         lastDecodeAt = 0
         queuedFrame = nil
@@ -211,7 +203,6 @@ final class FrameInterpolator {
         lock.lock()
         let isCurrent = active && generation == self.generation
         let previous = previousBuffer
-        let previousRawForUpshift = previousRawBuffer
         let previousPTS = self.previousPTS
         let gap = lastDecodeAt > 0 ? decodedAt - lastDecodeAt : 0
         lock.unlock()
@@ -226,7 +217,6 @@ final class FrameInterpolator {
         guard let previous else {
             lock.lock()
             previousBuffer = sourceForCompare
-            previousRawBuffer = pixelBuffer
             self.previousPTS = pts
             lastDecodeAt = decodedAt
             lock.unlock()
@@ -244,24 +234,9 @@ final class FrameInterpolator {
         guard shouldInterpolate else {
             lock.lock()
             previousBuffer = sourceForCompare
-            previousRawBuffer = pixelBuffer
             self.previousPTS = pts
             lastDecodeAt = decodedAt
-            if sad < FrameGenerationPlan.minimumMotionThreshold {
-                staticBypass += 1
-            }
-            let staticBypassCount = staticBypass
-            let now = CACurrentMediaTime()
-            var logStaticBypass = false
-            if now - lastStaticLogAt > 5 {
-                lastStaticLogAt = now
-                staticBypass = 0
-                logStaticBypass = true
-            }
             lock.unlock()
-            if logStaticBypass {
-                print(String(format: "fi: static bypass %d (sad %.3f)", staticBypassCount, sad))
-            }
             onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
@@ -269,7 +244,6 @@ final class FrameInterpolator {
 
         lock.lock()
         previousBuffer = sourceForCompare
-        previousRawBuffer = pixelBuffer
         self.previousPTS = pts
         lastDecodeAt = decodedAt
         lock.unlock()
@@ -307,8 +281,6 @@ final class FrameInterpolator {
             self.lock.lock()
             self.lastLatencyMs = ms
             let stillCurrent = self.active && generation == self.generation
-            let staticBypassCount = self.staticBypass
-            self.staticBypass = 0
             self.lock.unlock()
             self.onTiming?(ms)
             if error == nil, stillCurrent {
@@ -318,8 +290,7 @@ final class FrameInterpolator {
                 if isHDRSource {
                     if let hdrDestination = self.hdrOutputBuffer(),
                        FrameGenerationSource.upshiftPerceptualProxyToP010(
-                        src: destination, previousRaw: previousRawForUpshift,
-                        currentRaw: pixelBuffer, to: hdrDestination) {
+                        src: destination, to: hdrDestination) {
                         interpolated = hdrDestination
                         attachmentSource = pixelBuffer
                     } else {
@@ -339,8 +310,8 @@ final class FrameInterpolator {
                     let now = CACurrentMediaTime()
                     if now - self.lastPairLogAt > 5 {
                         self.lastPairLogAt = now
-                        print(String(format: "fi: interpolated %.2f ms (sad %.3f, attachments %@, staticBypass %d, hdr %d)",
-                                     ms, sad, attachmentsValid ? "ok" : "mismatch", staticBypassCount, isHDRSource ? 1 : 0))
+                        print(String(format: "fi: interpolated %.2f ms (sad %.3f, attachments %@, hdr %d)",
+                                     ms, sad, attachmentsValid ? "ok" : "mismatch", isHDRSource ? 1 : 0))
                     }
                     if attachmentsValid {
                         self.onOutput?(Output(interpolated: interpolated, real: pixelBuffer,
@@ -366,15 +337,16 @@ final class FrameInterpolator {
 
     private func finish(generation: Int) {
         var next: (CVPixelBuffer, CMTime, CFTimeInterval, CFTimeInterval)?
+        var previousToAdapt: CVPixelBuffer?
         lock.lock()
         if generation == self.generation {
             busy = false
             if let queuedFrame {
                 if let queuedPrevious {
                     previousBuffer = queuedPrevious.buffer
-                    previousRawBuffer = queuedPrevious.raw
                     previousPTS = queuedPrevious.pts
                     lastDecodeAt = queuedPrevious.decodedAt
+                    previousToAdapt = queuedPrevious.buffer
                     self.queuedPrevious = nil
                 }
                 next = queuedFrame
@@ -383,6 +355,14 @@ final class FrameInterpolator {
             }
         }
         lock.unlock()
+        if let previousToAdapt {
+            let adapted = adaptSource(previousToAdapt) ?? previousToAdapt
+            lock.lock()
+            if generation == self.generation, previousBuffer === previousToAdapt {
+                previousBuffer = adapted
+            }
+            lock.unlock()
+        }
         if let next {
             queue.async { [weak self] in
                 self?.process(next.0, pts: next.1, decodedAt: next.2,
@@ -452,17 +432,10 @@ final class FrameInterpolator {
         return pixelBuffer
     }
 
-    /// The decoder already produces an IOSurface-backed 1920×1080 420v/x420 buffer. Copying
-    /// a matching 420v buffer through the source pool costs a full-frame memcpy on every submit,
-    /// so use it directly. HDR x420 frames are converted to the 8-bit perceptual proxy once,
-    /// while the original 10-bit buffer is retained separately for static restoration.
+    /// The decoder already produces an IOSurface-backed 1920×1080 420v/x420 buffer. A matching
+    /// 420v buffer is used directly; only HDR x420 needs conversion to the 8-bit perceptual proxy.
+    /// The `sourcePool` reference is snapshotted under the lock; allocation and conversion follow.
     private func adaptSource(_ source: CVPixelBuffer) -> CVPixelBuffer? {
-        lock.lock()
-        defer { lock.unlock() }
-        return adaptSourceLocked(source)
-    }
-
-    private func adaptSourceLocked(_ source: CVPixelBuffer) -> CVPixelBuffer? {
         let sourceFormat = UInt32(CVPixelBufferGetPixelFormatType(source))
         if sourceFormat == FrameGenerationSource.eightBit420v,
            CVPixelBufferGetWidth(source) == width,
@@ -470,10 +443,13 @@ final class FrameInterpolator {
            CVPixelBufferGetBytesPerRowOfPlane(source, 0) >= width {
             return source
         }
+        lock.lock()
+        let pool = sourcePool
+        lock.unlock()
         guard FrameGenerationSource.isSupported(sourceFormat),
               CVPixelBufferGetWidth(source) == width,
               CVPixelBufferGetHeight(source) == height,
-              let pool = sourcePool else { return nil }
+              let pool else { return nil }
         var pixelBuffer: CVPixelBuffer?
         let aux: [String: Any] = [
             kCVPixelBufferPoolAllocationThresholdKey as String: 8,
diff --git a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
index d57e8ca..1c12ac1 100644
--- a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
@@ -35,13 +35,13 @@ final class FrameGenerationPlanTests: XCTestCase {
                                                             sad: 0.01))
     }
 
-    func testStaticFrameBypassesInterpolation() {
-        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
-                                                             current: 1.016,
-                                                             sad: 0.0005))
+    func testLowSadFramesStillInterpolateToAvoidCadenceJitter() {
+        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                            current: 1.016,
+                                                            sad: 0.0005))
         XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                             current: 1.016,
-                                                            sad: FrameGenerationPlan.minimumMotionThreshold))
+                                                            sad: 0.0))
     }
 
     func testNormalJitterWithin35msStillInterpolates() {
diff --git a/Tests/FramePlanningTests/FrameGenerationSourceTests.swift b/Tests/FramePlanningTests/FrameGenerationSourceTests.swift
index 179eb77..a6ddf7b 100644
--- a/Tests/FramePlanningTests/FrameGenerationSourceTests.swift
+++ b/Tests/FramePlanningTests/FrameGenerationSourceTests.swift
@@ -205,7 +205,7 @@ final class FrameGenerationSourceTests: XCTestCase {
         CVPixelBufferUnlockBaseAddress(proxy, [])
 
         XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
-            src: proxy, previousRaw: nil, currentRaw: nil, to: destination))
+            src: proxy, to: destination))
 
         let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
         CVPixelBufferLockBaseAddress(destination, .readOnly)
@@ -245,23 +245,6 @@ final class FrameGenerationSourceTests: XCTestCase {
         }
     }
 
-    private func fillUInt16Plane(_ buffer: CVPixelBuffer, plane: Int,
-                                 samplesPerRow: Int, rows: Int,
-                                 value: (Int, Int) -> UInt16) {
-        CVPixelBufferLockBaseAddress(buffer, [])
-        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
-        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else {
-            XCTFail("missing plane \(plane)")
-            return
-        }
-        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) / MemoryLayout<UInt16>.stride
-        let row = base.assumingMemoryBound(to: UInt16.self)
-        for y in 0..<rows {
-            let samples = row.advanced(by: y * stride)
-            for x in 0..<samplesPerRow { samples[x] = value(x, y) }
-        }
-    }
-
     private func readUInt16Plane(_ buffer: CVPixelBuffer, plane: Int,
                                  samplesPerRow: Int, rows: Int) -> [UInt16] {
         var result = [UInt16](repeating: 0, count: samplesPerRow * rows)
@@ -280,90 +263,35 @@ final class FrameGenerationSourceTests: XCTestCase {
         return result
     }
 
-    func testNativeRawStaticPixelsUseExactTenBitMean() {
-        let width = 32
-        let height = 8
-        guard let proxy = makePixelBuffer(width: width, height: height,
-                                          format: FrameGenerationSource.eightBit420v),
-              let previous = makePixelBuffer(width: width, height: height,
-                                             format: FrameGenerationSource.tenBit420v),
-              let current = makePixelBuffer(width: width, height: height,
-                                            format: FrameGenerationSource.tenBit420v),
-              let destination = makePixelBuffer(width: width, height: height,
-                                                format: FrameGenerationSource.tenBit420v) else {
-            XCTFail("pixel buffer allocation failed")
-            return
-        }
-        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { _, _ in 176 }
-        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 128 }
-        fillUInt16Plane(previous, plane: 0, samplesPerRow: width, rows: height) { _, _ in 600 << 6 }
-        fillUInt16Plane(current, plane: 0, samplesPerRow: width, rows: height) { _, _ in 604 << 6 }
-        fillUInt16Plane(previous, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }
-        fillUInt16Plane(current, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 514 << 6 }
-
-        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
-            src: proxy, previousRaw: previous, currentRaw: current, to: destination))
-
-        let luma = readUInt16Plane(destination, plane: 0, samplesPerRow: width, rows: height)
-        XCTAssertEqual(luma[0], 602 << 6)
-        XCTAssertEqual(luma[width - 1], 602 << 6)
-        let chroma = readUInt16Plane(destination, plane: 1, samplesPerRow: width, rows: height / 2)
-        XCTAssertEqual(chroma[0], 513 << 6)
-    }
-
-    func testNativeRawMotionPixelsSmoothQuantizationJitterButPreserveSharpEdges() {
-        let width = 32
-        let height = 16
-        let centerX = 16
-        let centerY = 8
+    func testPureProxyUpshiftAppliesInverseLUTPerPixel() {
+        let width = 4
+        let height = 4
         let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
         let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
-        func proxyCode(_ code: Int) -> UInt8 { forward[code] }
-        func restoredCode(_ code: Int) -> Int { Int(inverse[Int(forward[code])] >> 6) }
         guard let proxy = makePixelBuffer(width: width, height: height,
                                           format: FrameGenerationSource.eightBit420v),
-              let previous = makePixelBuffer(width: width, height: height,
-                                             format: FrameGenerationSource.tenBit420v),
-              let current = makePixelBuffer(width: width, height: height,
-                                            format: FrameGenerationSource.tenBit420v),
               let destination = makePixelBuffer(width: width, height: height,
                                                 format: FrameGenerationSource.tenBit420v) else {
             XCTFail("pixel buffer allocation failed")
             return
         }
-
-        let proxyCenter = proxyCode(600)
-        let proxyJitter = proxyCode(604)
-        let proxyEdge = proxyCode(700)
-        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { x, y in
-            if x == centerX, y == centerY { return proxyCenter }
-            if y == centerY, x == centerX - 1 || x == centerX + 1 { return proxyJitter }
-            if x == centerX, y == centerY - 1 { return proxyJitter }
-            if x == centerX, y == centerY + 1 { return proxyEdge }
-            return proxyCenter
+        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { x, _ in
+            x == 1 ? forward[700] : forward[100]
         }
         fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 128 }
-        fillUInt16Plane(previous, plane: 0, samplesPerRow: width, rows: height) { _, _ in 500 << 6 }
-        fillUInt16Plane(current, plane: 0, samplesPerRow: width, rows: height) { _, _ in 700 << 6 }
-        fillUInt16Plane(previous, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }
-        fillUInt16Plane(current, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }
 
         XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
-            src: proxy, previousRaw: previous, currentRaw: current, to: destination))
+            src: proxy, to: destination))
 
         let luma = readUInt16Plane(destination, plane: 0, samplesPerRow: width, rows: height)
-        let center = Int(luma[centerY * width + centerX] >> 6)
-        let border = Int(luma[centerY * width] >> 6)
-        let jitter = restoredCode(604)
-        let expected = (restoredCode(600) + jitter + jitter + jitter + 2) / 4
-        XCTAssertEqual(center, expected)
-        XCTAssertEqual(border, restoredCode(600))
-        XCTAssertLessThan(center, restoredCode(700) - 30)
+        XCTAssertEqual(luma[1], inverse[Int(forward[700])])
+        XCTAssertNotEqual(luma[1], inverse[Int(forward[100])])
     }
 
-    func testNativeRawFallbackUsesInverseLUTWithoutRawFrames() {
-        let width = 2
-        let height = 2
+    func testPureProxyUpshiftKeepsInterleavedChromaSamplesIndependent() {
+        let width = 6
+        let height = 4
+        let samples: [UInt8] = [132, 134, 131, 128, 129, 133]
         guard let proxy = makePixelBuffer(width: width, height: height,
                                           format: FrameGenerationSource.eightBit420v),
               let destination = makePixelBuffer(width: width, height: height,
@@ -372,91 +300,17 @@ final class FrameGenerationSourceTests: XCTestCase {
             return
         }
         fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { _, _ in 176 }
-        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 128 }
-
-        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
-            src: proxy, previousRaw: nil, currentRaw: nil, to: destination))
-
-        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
-        let luma = readUInt16Plane(destination, plane: 0, samplesPerRow: width, rows: height)
-        XCTAssertEqual(luma[0], inverse[176])
-    }
-
-    func testNativeRawBlendAtDeltaTwelveUsesFiftyPercentMix() {
-        let width = 32
-        let height = 8
-        let centerX = 16
-        let centerY = 4
-        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
-        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
-        let proxyByte = forward[620]
-        let vtCode = Int(inverse[Int(proxyByte)] >> 6)
-        guard let proxy = makePixelBuffer(width: width, height: height,
-                                          format: FrameGenerationSource.eightBit420v),
-              let previous = makePixelBuffer(width: width, height: height,
-                                             format: FrameGenerationSource.tenBit420v),
-              let current = makePixelBuffer(width: width, height: height,
-                                            format: FrameGenerationSource.tenBit420v),
-              let destination = makePixelBuffer(width: width, height: height,
-                                                format: FrameGenerationSource.tenBit420v) else {
-            XCTFail("pixel buffer allocation failed")
-            return
+        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { x, _ in
+            samples[x % samples.count]
         }
-        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { _, _ in proxyByte }
-        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 128 }
-        fillUInt16Plane(previous, plane: 0, samplesPerRow: width, rows: height) { _, _ in 600 << 6 }
-        fillUInt16Plane(current, plane: 0, samplesPerRow: width, rows: height) { _, _ in 612 << 6 }
-        fillUInt16Plane(previous, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }
-        fillUInt16Plane(current, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 512 << 6 }
 
         XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
-            src: proxy, previousRaw: previous, currentRaw: current, to: destination))
-
-        let nativeMean = (600 + 612 + 1) >> 1
-        let weight = 12 - 4
-        let expected = ((nativeMean * (16 - weight) + vtCode * weight + 8) >> 4) << 6
-        let luma = readUInt16Plane(destination, plane: 0, samplesPerRow: width, rows: height)
-        XCTAssertEqual(luma[centerY * width + centerX], UInt16(expected))
-        XCTAssertEqual(luma[0], UInt16(expected))
-    }
+            src: proxy, to: destination))
 
-    func testNativeRawChromaMotionDequantizesAndSmoothsEightBitSteps() {
-        let width = 32
-        let height = 16
-        let centerX = 16
-        let centerY = 4
-        let center: UInt8 = 132
-        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
-        guard let proxy = makePixelBuffer(width: width, height: height,
-                                          format: FrameGenerationSource.eightBit420v),
-              let previous = makePixelBuffer(width: width, height: height,
-                                             format: FrameGenerationSource.tenBit420v),
-              let current = makePixelBuffer(width: width, height: height,
-                                            format: FrameGenerationSource.tenBit420v),
-              let destination = makePixelBuffer(width: width, height: height,
-                                                format: FrameGenerationSource.tenBit420v) else {
-            XCTFail("pixel buffer allocation failed")
-            return
-        }
-        fillUInt8Plane(proxy, plane: 0, samplesPerRow: width, rows: height) { _, _ in forward[600] }
-        fillUInt8Plane(proxy, plane: 1, samplesPerRow: width, rows: height / 2) { x, y in
-            if x == centerX, y == centerY { return center }
-            if x == centerX - 1 || x == centerX + 1 { return 134 }
-            if x == centerX, y == centerY - 1 || y == centerY + 1 { return 131 }
-            return center
+        let chroma = readUInt16Plane(destination, plane: 1,
+                                     samplesPerRow: width, rows: height / 2)
+        for x in 0..<width {
+            XCTAssertEqual(chroma[x], UInt16(samples[x]) << 8)
         }
-        fillUInt16Plane(previous, plane: 0, samplesPerRow: width, rows: height) { _, _ in 600 << 6 }
-        fillUInt16Plane(current, plane: 0, samplesPerRow: width, rows: height) { _, _ in 600 << 6 }
-        fillUInt16Plane(previous, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 500 << 6 }
-        fillUInt16Plane(current, plane: 1, samplesPerRow: width, rows: height / 2) { _, _ in 524 << 6 }
-
-        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
-            src: proxy, previousRaw: previous, currentRaw: current, to: destination))
-
-        let centerCode = Int(center) << 2
-        let expected = (centerCode + 536 + 536 + 524 + 524 + 2) / 5
-        let chroma = readUInt16Plane(destination, plane: 1, samplesPerRow: width, rows: height / 2)
-        XCTAssertEqual(chroma[centerY * width + centerX], UInt16(expected << 6))
-        XCTAssertNotEqual(chroma[centerY * width + centerX], UInt16(center) << 8)
     }
 }
````

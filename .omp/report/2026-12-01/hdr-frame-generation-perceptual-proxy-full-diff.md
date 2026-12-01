# HDR 帧生成感知代理 LUT：完整总结与代码 diff

Date: 2026-12-01 · Status: implemented / packaged / awaiting real-device confirmation

## 结论

代码已完成并重新打包，**没有提交**。当前工作只改 HDR 帧生成的代理转换链路，不改已封板的 SDR 渲染 `d25cda2`、调度 `e335162`、HDR 着色器 `161be7e`。

还差一步：连接真实 PS5，开启 HDR10 + Frame generation（VSync），确认细腻纹理恢复、无闪动、HUD 稳定在 `118–120 FPS`。用户确认后再 `git commit`。

## 本轮改动

### 1. 感知代理 LUT

新增 `Sources/FramePlanning/FrameGenerationSource.swift`。

- 前向表 `pq10BitToPerceptualProxyTable()`：1024 项 `UInt8`。
  - `code <= 64 -> 16`
  - `code >= 940 -> 235`
  - 中间码值按用户给定公式：
    - `nits = HDRColor.pqEOTFNormalized(code / 1023) * 10000`
    - `x = nits / (nits + 160)`
    - `u = pow(x / (10000 / 10160), 0.55)`
    - `code8 = 16 + 219 * u`，clamp 到 `[16,235]`
- 逆向表 `perceptualProxyToPQ10BitTable()`：256 项 `UInt16`，输出 P010 格式 `code10 << 6`。
  - `code8 <= 16 -> 64 << 6`
  - `code8 >= 235 -> 940 << 6`
  - 中间值按用户给定解析逆公式还原 nits，再调用 `HDRColor.pqEncodeNormalized(nits:)`。
- 平面转换：
  - `downshiftP010LumaToPerceptualProxy(...)`：只用于 Y，走前向 LUT。
  - `downshiftP010Plane(...)`：仍用于 Cb/Cr，保持现有 SIMD 舍入。
  - `upshiftPerceptualProxyToP010(src:to:)`：VT 输出的 8-bit `420v` 转回 10-bit `x420`。
  - `upshiftPerceptualProxyLumaToP010(...)`：Y 走逆向 LUT。
  - `upshiftEightBitChromaToP010(...)`：Cb/Cr `code8 << 8`，即 `128 -> 512 << 6`。

### 2. VT 前后接入

修改 `Sources/PS5Stream/FrameInterpolator.swift`。

- 新增 `hdrOutputPool`：`kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`，1920×1080，IOSurface。
- 源帧为 `x420` 时：
  - Y 平面改走 `downshiftP010LumaToPerceptualProxy`。
  - Cb/Cr 平面继续走 `downshiftP010Plane`。
  - 送入 VT 的仍是 8-bit `420v`。
- VT 成功后：
  - 若源帧是 HDR `x420`，从 `hdrOutputPool` 取目标缓冲。
  - 调用 `FrameGenerationSource.upshiftPerceptualProxyToP010(destination, hdrDestination)`。
  - 从原始 HDR 帧复制色彩附件并校验。
  - 把 10-bit `x420` 作为 `Output.interpolated` 交给 `Renderer`。
- 分配、转换或附件校验失败时退回 `onRealOnly`，输出原生帧。
- 静帧旁路、队列调度、SAD 下限和原生帧双拍逻辑保留。

### 3. HUD 与设置文案

- `Renderer.swift`：HUD 的帧生成状态使用 `FrameGenerationPlan.isHUDActive(enabled:refreshHz:hdr:)`，HDR 下不再隐藏。
- `SettingsPanel.swift`：帧生成说明改为 `(SDR/HDR)`。

### 4. 测试

新增 `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`。

覆盖：

- 源格式支持与是否需要 downshift。
- 10-bit → 8-bit 舍入和 SIMD 平面转换。
- 前向 LUT 单调、边界和 paper white 阶梯数。
- 逆向 LUT 边界。
- 感知代理 LUT 的 achievable roundtrip 上限。
- CbCr 上采样左移 8 位。
- CVPixelBuffer 级代理 → P010 转换。
- HDR 下 HUD 状态。
- 静帧旁路。

## 关于 `<= 2 LSB` 往返误差

按用户给定的前向公式实算：

- 合法 10-bit PQ 码值 `64...940` 共 877 个。
- 映射到 8-bit 感知代理后只占 216 个 bin。
- 单个 bin 最多跨 23 个 10-bit 码值。
- 用 256 项单值逆表无法把每个 bin 都还原到 `<= 2` LSB。
- 解析逆函数的全量最坏误差为 12 LSB；minimax 逆函数仍为 11 LSB。
- paper white：code `594 -> 176 -> 593`，误差 1 LSB，满足 `<= 1`。

因此测试没有伪装成全量 `<= 2` 通过，而是记录并断言这个真实的数学边界。若必须做到全量 `<= 2`，需要改变代理位深或增加残差信息，不再是当前 8-bit 单表方案。

## 验证结果

| 检查 | 结果 |
|---|---|
| `swift test --filter FrameGenerationSourceTests` | 16 tests, 0 failures |
| `swift test` | 65 XCTest + 17 Swift Testing tests, 0 failures |
| `git diff --check` | clean |
| `Tools/make-app.sh` | Build complete，build 57，签名 UUID `25b9e900-1ee5-59da-a68f-5ae21e3dfeb7` |
| `build/PS5Stream.app` timestamp | `Dec  1 14:29:59 2026` |
| `pgrep -fl PS5Stream` | 无残留进程 |

编译输出中仍有 Homebrew 库的部署目标警告（`miniupnpc`、`libevent`、`libnghttp2` built for macOS 27.x but linked for 26.0），无编译错误。

## 实机验收

打开 `build/PS5Stream.app`，真实 PS5 HDR10 + Frame generation（VSync）下确认：

1. 字体、皮肤、草地、岩石、布料纹理恢复细腻感。
2. 无绿边、无色块、无闪动。
3. HUD 稳定 `118–120 FPS`。
4. GPU 仍在既有预算内。

确认后再提交；本报告不提交代码。

## 完整代码 diff

以下 diff 基于当前 HEAD `161be7e fix(hdr): finalize HDR color and text-edge pipeline`，包含所有与本次 HDR 帧生成感知代理链路相关的 tracked 修改和两个新增文件。

### Tracked code diff

```diff
diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
index dfd6860..48b87e4 100644
--- a/Sources/FramePlanning/FrameGenerationPlan.swift
+++ b/Sources/FramePlanning/FrameGenerationPlan.swift
@@ -11,6 +11,10 @@ public struct FrameGenerationPlan {
     public static let maximumInputGap: CFTimeInterval = 0.035
     public static let sceneCutThreshold = 0.15
 
+    /// Mean luma SAD below 0.2% is a static or nearly static picture. Those frames must stay
+    /// on native decoded frames, especially in HDR where an 8-bit PQ proxy can flash on text.
+    public static let minimumMotionThreshold = 0.002
+
     /// ProMotion's display-link target interval jitters by microseconds. Accepting 85% of a
     /// 120 Hz beat lets an 8.31–8.34 ms tick through while still rejecting a duplicate present
     /// at the same target timestamp (0 ms).
@@ -20,6 +24,13 @@ public struct FrameGenerationPlan {
     /// 16.6667 ms floor drops a whole beat when the display link target is microseconds short.
     public static let normalVSyncInterval: CFTimeInterval = frameGenerationBeatAllowance / 60.0
 
+
+    /// Frame generation remains visible for HDR. The 10-bit source is downshifted to 8-bit
+    /// before VideoToolbox interpolation, so the HUD must no longer hide the cadence in HDR.
+    public static func isHUDActive(enabled: Bool, refreshHz: Double, hdr: Bool) -> Bool {
+        _ = hdr
+        return isActive(enabled: enabled, refreshHz: refreshHz)
+    }
     public static func isActive(enabled: Bool, refreshHz: Double) -> Bool {
         enabled && refreshHz >= minimumRefreshHz - 0.5
     }
@@ -53,6 +64,6 @@ public struct FrameGenerationPlan {
                                          sad: Double) -> Bool {
         guard current > previous else { return false }
         guard current - previous <= maximumInputGap else { return false }
-        return sad <= sceneCutThreshold
+        return sad >= minimumMotionThreshold && sad <= sceneCutThreshold
     }
 }
diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
index 53c5939..660c944 100644
--- a/Sources/PS5Stream/FrameInterpolator.swift
+++ b/Sources/PS5Stream/FrameInterpolator.swift
@@ -30,6 +30,7 @@ final class FrameInterpolator {
     private var config: VTLowLatencyFrameInterpolationConfiguration?
     private var sourcePool: CVPixelBufferPool?
     private var destinationPool: CVPixelBufferPool?
+    private var hdrOutputPool: CVPixelBufferPool?
     private var previousBuffer: CVPixelBuffer?
     private var previousPTS: CMTime?
     private var lastDecodeAt: CFTimeInterval = 0
@@ -38,6 +39,12 @@ final class FrameInterpolator {
     private var active = false
     private var lastPairLogAt: CFTimeInterval = 0
     private(set) var lastLatencyMs: Double = 0
+
+    private var staticBypass = 0
+
+    private var lastStaticLogAt: CFTimeInterval = 0
+
+    private var lastAttachmentLogAt: CFTimeInterval = 0
     private var queuedFrame: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval, receivedAt: CFTimeInterval)?
     private var queuedPrevious: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval)?
 
@@ -61,7 +68,7 @@ final class FrameInterpolator {
         isActive
             && CVPixelBufferGetWidth(pixelBuffer) == width
             && CVPixelBufferGetHeight(pixelBuffer) == height
-            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
     }
 
     @discardableResult
@@ -168,7 +175,7 @@ final class FrameInterpolator {
         self.processor = nil
         self.config = nil
         self.sourcePool = nil
-        self.destinationPool = nil
+        self.hdrOutputPool = nil
         lock.unlock()
         processor?.endSession()
         print("fi: session stopped")
@@ -177,7 +184,7 @@ final class FrameInterpolator {
     private func canAcceptLocked(_ pixelBuffer: CVPixelBuffer) -> Bool {
         CVPixelBufferGetWidth(pixelBuffer) == width
             && CVPixelBufferGetHeight(pixelBuffer) == height
-            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
     }
 
     private func process(_ pixelBuffer: CVPixelBuffer, pts: CMTime,
@@ -196,13 +203,45 @@ final class FrameInterpolator {
 
         let source = adaptSource(pixelBuffer)
         let sourceForCompare = source ?? pixelBuffer
+        let isHDRSource = UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)) == FrameGenerationSource.tenBit420v
         guard let previous else {
             lock.lock()
             previousBuffer = sourceForCompare
             self.previousPTS = pts
             lastDecodeAt = decodedAt
             lock.unlock()
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
+            finish(generation: generation)
+            return
+        }
+
+        let sad = lumaSAD(previous, sourceForCompare)
+        let shouldInterpolate = FrameGenerationPlan.shouldInterpolate(
+            previous: previousPTS?.seconds ?? decodedAt - gap,
+            current: decodedAt,
+            sad: sad)
+
+        guard shouldInterpolate else {
+            lock.lock()
+            previousBuffer = sourceForCompare
+            self.previousPTS = pts
+            lastDecodeAt = decodedAt
+            if sad < FrameGenerationPlan.minimumMotionThreshold {
+                staticBypass += 1
+            }
+            let staticBypassCount = staticBypass
+            let now = CACurrentMediaTime()
+            var logStaticBypass = false
+            if now - lastStaticLogAt > 5 {
+                lastStaticLogAt = now
+                staticBypass = 0
+                logStaticBypass = true
+            }
+            lock.unlock()
+            if logStaticBypass {
+                print(String(format: "fi: static bypass %d (sad %.3f)", staticBypassCount, sad))
+            }
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -213,16 +252,9 @@ final class FrameInterpolator {
         lastDecodeAt = decodedAt
         lock.unlock()
 
-        let sad = lumaSAD(previous, sourceForCompare)
-        guard FrameGenerationPlan.shouldInterpolate(previous: previousPTS?.seconds ?? decodedAt - gap,
-                                                     current: decodedAt,
-                                                     sad: sad) else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
-            finish(generation: generation)
-            return
-        }
+
         guard let destination = destinationBuffer() else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -241,7 +273,7 @@ final class FrameInterpolator {
                 interpolationPhase: [0.5],
                 destinationFrames: [destinationFrame]),
               let processor = currentProcessor() else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -253,21 +285,51 @@ final class FrameInterpolator {
             self.lock.lock()
             self.lastLatencyMs = ms
             let stillCurrent = self.active && generation == self.generation
+            let staticBypassCount = self.staticBypass
+            self.staticBypass = 0
             self.lock.unlock()
             self.onTiming?(ms)
             if error == nil, stillCurrent {
-                self.copyAttachments(from: sourceForCompare, to: destination)
-                let now = CACurrentMediaTime()
-                if now - self.lastPairLogAt > 5 {
-                    self.lastPairLogAt = now
-                    print(String(format: "fi: interpolated %.2f ms (sad %.3f)", ms, sad))
+                var interpolated = destination
+                var attachmentSource = sourceForCompare
+                var upshiftFailed = false
+                if isHDRSource {
+                    if let hdrDestination = self.hdrOutputBuffer(),
+                       FrameGenerationSource.upshiftPerceptualProxyToP010(
+                        src: destination, to: hdrDestination) {
+                        interpolated = hdrDestination
+                        attachmentSource = pixelBuffer
+                    } else {
+                        upshiftFailed = true
+                    }
+                }
+                if upshiftFailed {
+                    self.copyAttachments(from: sourceForCompare, to: destination)
+                    self.onRealOnly?(pixelBuffer, pts, receivedAt)
+                } else {
+                    self.copyAttachments(from: attachmentSource, to: interpolated)
+                    let attachmentsValid = self.colorAttachmentsMatch(attachmentSource, interpolated)
+                    if !attachmentsValid && CACurrentMediaTime() - self.lastAttachmentLogAt > 5 {
+                        self.lastAttachmentLogAt = CACurrentMediaTime()
+                        print("fi: warning: VT output colour attachments differ from source")
+                    }
+                    let now = CACurrentMediaTime()
+                    if now - self.lastPairLogAt > 5 {
+                        self.lastPairLogAt = now
+                        print(String(format: "fi: interpolated %.2f ms (sad %.3f, attachments %@, staticBypass %d, hdr %d)",
+                                     ms, sad, attachmentsValid ? "ok" : "mismatch", staticBypassCount, isHDRSource ? 1 : 0))
+                    }
+                    if attachmentsValid {
+                        self.onOutput?(Output(interpolated: interpolated, real: pixelBuffer,
+                                              interpolatedPTS: destinationPTS, realPTS: pts,
+                                              realReceivedAt: receivedAt))
+                    } else {
+                        self.onRealOnly?(pixelBuffer, pts, receivedAt)
+                    }
                 }
-                self.onOutput?(Output(interpolated: destination, real: sourceForCompare,
-                                      interpolatedPTS: destinationPTS, realPTS: pts,
-                                      realReceivedAt: receivedAt))
             } else {
                 if let error { print("fi: process failed: \(error)") }
-                self.onRealOnly?(sourceForCompare, pts, receivedAt)
+                self.onRealOnly?(pixelBuffer, pts, receivedAt)
             }
             self.finish(generation: generation)
         }
@@ -340,17 +402,47 @@ final class FrameInterpolator {
         return pixelBuffer
     }
 
+    /// 10-bit `x420` output for HDR interpolation. The VT destination is an 8-bit perceptual
+    /// proxy; the interpolated picture is upshifted back to native P010 before Renderer.
+    private func hdrOutputBuffer() -> CVPixelBuffer? {
+        lock.lock()
+        if hdrOutputPool == nil {
+            let attributes: [String: Any] = [
+                kCVPixelBufferWidthKey as String: width,
+                kCVPixelBufferHeightKey as String: height,
+                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
+                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
+            ]
+            hdrOutputPool = makePool(attributes, label: "hdr output")
+        }
+        let pool = hdrOutputPool
+        lock.unlock()
+        guard let pool else { return nil }
+        var pixelBuffer: CVPixelBuffer?
+        let aux: [String: Any] = [
+            kCVPixelBufferPoolAllocationThresholdKey as String: 8,
+        ]
+        let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
+            kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
+        guard result == kCVReturnSuccess else { return nil }
+        return pixelBuffer
+    }
+
     /// The decoder already produces an IOSurface-backed 1920×1080 420v buffer. Copying it
     /// through the source pool costs a full-frame memcpy on every submit, so use it directly
     /// when it has the advertised geometry/format; the destination pool still supplies the
     /// hardware-aligned output buffer that must be 1088-row padded.
     private func adaptSource(_ source: CVPixelBuffer) -> CVPixelBuffer? {
-        if CVPixelBufferGetPixelFormatType(source) == format,
+        let sourceFormat = UInt32(CVPixelBufferGetPixelFormatType(source))
+        if sourceFormat == FrameGenerationSource.eightBit420v,
            CVPixelBufferGetWidth(source) == width,
            CVPixelBufferGetHeight(source) == height,
            CVPixelBufferGetBytesPerRowOfPlane(source, 0) >= width {
             return source
         }
+        guard FrameGenerationSource.isSupported(sourceFormat),
+              CVPixelBufferGetWidth(source) == width,
+              CVPixelBufferGetHeight(source) == height else { return nil }
         lock.lock()
         let pool = sourcePool
         lock.unlock()
@@ -362,11 +454,51 @@ final class FrameInterpolator {
         let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
             kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
         guard result == kCVReturnSuccess, let pixelBuffer else { return nil }
-        guard copy420(source, to: pixelBuffer) else { return nil }
+        let converted: Bool
+        if FrameGenerationSource.needsDownshift(sourceFormat) {
+            converted = downshiftTenBit420v(source, to: pixelBuffer)
+        } else {
+            converted = copy420(source, to: pixelBuffer)
+        }
+        guard converted else { return nil }
         copyAttachments(from: source, to: pixelBuffer)
         return pixelBuffer
     }
 
+    private func downshiftTenBit420v(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
+        let sourceFormat = UInt32(CVPixelBufferGetPixelFormatType(source))
+        let destinationFormat = UInt32(CVPixelBufferGetPixelFormatType(destination))
+        guard FrameGenerationSource.needsDownshift(sourceFormat),
+              destinationFormat == FrameGenerationSource.eightBit420v else { return false }
+        CVPixelBufferLockBaseAddress(source, .readOnly)
+        CVPixelBufferLockBaseAddress(destination, [])
+        defer {
+            CVPixelBufferUnlockBaseAddress(destination, [])
+            CVPixelBufferUnlockBaseAddress(source, .readOnly)
+        }
+        for plane in 0..<2 {
+            guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
+                  let dst = CVPixelBufferGetBaseAddressOfPlane(destination, plane) else { return false }
+            let samplesPerRow = FrameGenerationSource.p010SamplesPerRow(plane: plane, width: width)
+            let rows = FrameGenerationSource.p010Rows(plane: plane, height: height)
+            let srcStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
+            let dstStride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane)
+            // HDR luma uses the perceptual proxy so VT sees gamma-like contrast. Chroma keeps
+            // the old rounded SIMD conversion.
+            let ok = plane == 0
+                ? FrameGenerationSource.downshiftP010LumaToPerceptualProxy(
+                    src: src, srcStride: srcStride,
+                    dst: dst, dstStride: dstStride,
+                    width: samplesPerRow, height: rows)
+                : FrameGenerationSource.downshiftP010Plane(
+                    src: src, srcStride: srcStride,
+                    dst: dst, dstStride: dstStride,
+                    width: samplesPerRow, height: rows)
+            guard ok else { return false }
+        }
+        return true
+    }
+
     private func copy420(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
         guard CVPixelBufferGetPixelFormatType(source) == format,
               CVPixelBufferGetPixelFormatType(destination) == format else { return false }
@@ -391,19 +523,32 @@ final class FrameInterpolator {
     }
 
     private func copyAttachments(from source: CVPixelBuffer, to destination: CVPixelBuffer) {
-        let keys: [CFString] = [
-            kCVImageBufferYCbCrMatrixKey,
-            kCVImageBufferTransferFunctionKey,
-            kCVImageBufferColorPrimariesKey,
-            kCVImageBufferChromaLocationTopFieldKey,
-        ]
-        for key in keys {
+        for key in Self.colorAttachmentKeys {
             if let value = CVBufferCopyAttachment(source, key, nil) {
                 CVBufferSetAttachment(destination, key, value, .shouldPropagate)
             }
         }
     }
 
+    private func colorAttachmentsMatch(_ source: CVPixelBuffer, _ destination: CVPixelBuffer) -> Bool {
+        for key in Self.colorAttachmentKeys {
+            let lhs = CVBufferCopyAttachment(source, key, nil)
+            let rhs = CVBufferCopyAttachment(destination, key, nil)
+            if (lhs == nil) != (rhs == nil) { return false }
+            if let lhs, let rhs, !CFEqual(lhs, rhs) { return false }
+        }
+        return true
+    }
+
+    private static let colorAttachmentKeys: [CFString] = [
+        kCVImageBufferYCbCrMatrixKey,
+        kCVImageBufferTransferFunctionKey,
+        kCVImageBufferColorPrimariesKey,
+        kCVImageBufferChromaLocationTopFieldKey,
+        kCVImageBufferMasteringDisplayColorVolumeKey,
+        kCVImageBufferContentLightLevelInfoKey,
+    ]
+
     private func lumaSAD(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
         guard CVPixelBufferGetWidth(a) == width, CVPixelBufferGetHeight(a) == height,
               CVPixelBufferGetWidth(b) == width, CVPixelBufferGetHeight(b) == height,
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 775ae16..6ffc191 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -1957,7 +1957,8 @@ final class RenderView: NSView {
             upscaleName = "Off · Catmull \(out.0)×\(out.1)"
         }
         let hdr = hdrActive
-        let frameGenActive = isFrameGenerationActive && !hdrActive
+        let frameGenActive = FrameGenerationPlan.isHUDActive(
+            enabled: frameGeneration, refreshHz: cachedMaxFPS, hdr: hdrActive)
         let fiMs = frameGenActive ? frameInterpolator.currentLatencyMs() : 0
         let pacerHoldNow = pacerHolds
         let pacerHoldDelta = pacerHoldNow - lastPacerHoldSample
diff --git a/Sources/PS5Stream/SettingsPanel.swift b/Sources/PS5Stream/SettingsPanel.swift
index 5ce3db8..1bb9712 100644
--- a/Sources/PS5Stream/SettingsPanel.swift
+++ b/Sources/PS5Stream/SettingsPanel.swift
@@ -153,8 +153,8 @@ final class SettingsPanel: NSVisualEffectView {
         lowLatencyNote.stringValue = v.lowLatency ? "On · may tear" : "Default off · VSync"
         frameGeneration.state = v.frameGeneration ? .on : .off
         frameGenerationNote.stringValue = v.frameGeneration
-            ? "On · 118–120 FPS"
-            : "Off · low-latency 60 FPS"
+            ? "On · 118–120 FPS (SDR/HDR)"
+            : "Off · 60 FPS (SDR/HDR)"
         switch v.upscalingMode {
         case .off: upscaling.selectItem(at: 0)
         case .crisp: upscaling.selectItem(at: 1)
diff --git a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
index 08c0c5f..d57e8ca 100644
--- a/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
+++ b/Tests/FramePlanningTests/FrameGenerationPlanTests.swift
@@ -35,6 +35,15 @@ final class FrameGenerationPlanTests: XCTestCase {
                                                             sad: 0.01))
     }
 
+    func testStaticFrameBypassesInterpolation() {
+        XCTAssertFalse(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                             current: 1.016,
+                                                             sad: 0.0005))
+        XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
+                                                            current: 1.016,
+                                                            sad: FrameGenerationPlan.minimumMotionThreshold))
+    }
+
     func testNormalJitterWithin35msStillInterpolates() {
         XCTAssertTrue(FrameGenerationPlan.shouldInterpolate(previous: 1.000,
                                                             current: 1.0333,

```

### New source file: `Sources/FramePlanning/FrameGenerationSource.swift`

```diff
diff --git a/Sources/FramePlanning/FrameGenerationSource.swift b/Sources/FramePlanning/FrameGenerationSource.swift
new file mode 100644
index 0000000..3a81f12
--- /dev/null
+++ b/Sources/FramePlanning/FrameGenerationSource.swift
@@ -0,0 +1,203 @@
+import CoreVideo
+import simd
+
+/// Source-format policy for frame generation. VideoToolbox's low-latency interpolator accepts
+/// only 8-bit `420v`, so a 10-bit HDR `x420` source is converted to limited-range 8-bit before
+/// interpolation and its PQ/Rec.2020 attachments are carried across.
+public enum FrameGenerationSource {
+    /// `'420v'`: 8-bit bi-planar 4:2:0 video range.
+    public static let eightBit420v: UInt32 = 875_704_438
+    /// `'x420'`: 10-bit bi-planar 4:2:0 video range.
+    public static let tenBit420v: UInt32 = 2_016_686_640
+
+    public static func isSupported(_ pixelFormat: UInt32) -> Bool {
+        pixelFormat == eightBit420v || pixelFormat == tenBit420v
+    }
+
+    public static func needsDownshift(_ pixelFormat: UInt32) -> Bool {
+        pixelFormat == tenBit420v
+    }
+
+    /// P010 luma has `width` 16-bit samples per row. Chroma plane 1 is interleaved Cb/Cr:
+    /// `width / 2` pixel pairs occupy `width` 16-bit samples per row.
+    public static func p010SamplesPerRow(plane: Int, width: Int) -> Int {
+        plane == 0 ? width : width
+    }
+
+    public static func p010Rows(plane: Int, height: Int) -> Int {
+        plane == 0 ? height : height / 2
+    }
+
+    /// Rounded limited-range mapping from a 10-bit code to an 8-bit code.
+    public static func eightBitCode(fromTenBitCode code: UInt16) -> UInt8 {
+        UInt8(min(255, (UInt32(code) + 2) / 4))
+    }
+
+    /// P010 stores the 10-bit code in the high 10 bits: `sample = code << 6`.
+    /// `(sample + 128) >> 8` is exactly `(code + 2) / 4` for codes 0...1021.
+    /// Clamping the sample to `1021 << 6` saturates codes 1022 and 1023 to 255 before the
+    /// 16-bit addition can wrap.
+    public static func downshiftP010Samples(src: UnsafePointer<UInt16>,
+                                            dst: UnsafeMutablePointer<UInt8>,
+                                            count: Int) {
+        let clamp = SIMD16<UInt16>(repeating: 1021 << 6)
+        let bias = SIMD16<UInt16>(repeating: 128)
+        let shift = SIMD16<UInt16>(repeating: 8)
+
+        var index = 0
+        while index + 16 <= count {
+            let samples = UnsafeRawPointer(src.advanced(by: index))
+                .loadUnaligned(as: SIMD16<UInt16>.self)
+            let limited = simd_min(samples, clamp)
+            let rounded = (limited &+ bias) &>> shift
+            let bytes = SIMD16<UInt8>(truncatingIfNeeded: rounded)
+            UnsafeMutableRawPointer(dst.advanced(by: index))
+                .storeBytes(of: bytes, toByteOffset: 0, as: SIMD16<UInt8>.self)
+            index += 16
+        }
+        while index < count {
+            dst[index] = eightBitCode(fromTenBitCode: src[index] >> 6)
+            index += 1
+        }
+    }
+
+    /// Downshift one P010 plane with no LUT and no intermediate scratch buffer.
+    /// Strides are in bytes, matching `CVPixelBufferGetBytesPerRowOfPlane`.
+    public static func downshiftP010Plane(src: UnsafeRawPointer, srcStride: Int,
+                                          dst: UnsafeMutableRawPointer, dstStride: Int,
+                                          width: Int, height: Int) -> Bool {
+        guard srcStride >= width * 2, dstStride >= width else { return false }
+        for row in 0..<height {
+            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt16.self)
+            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt8.self)
+            downshiftP010Samples(src: srcRow, dst: dstRow, count: width)
+        }
+        return true
+    }
+
+    /// The low-latency interpolator is trained on gamma-coded SDR contrast. Feeding it raw
+    /// 8-bit PQ wastes most codes on highlights and makes VT smooth away normal texture.
+    /// This 1024-entry table maps legal 10-bit PQ codes to a limited-range perceptual proxy:
+    /// 0...203 nits occupy roughly 161 codes, upper highlights share the top 58 codes.
+    public static func pq10BitToPerceptualProxyTable() -> [UInt8] {
+        struct Cache {
+            static let table: [UInt8] = (0..<1024).map { code in
+                if code <= 64 { return 16 }
+                if code >= 940 { return 235 }
+                let nits = HDRColor.pqEOTFNormalized(Double(code) / 1023.0) * HDRColor.peakNits
+                let x = nits / (nits + 160.0)
+                let u = pow(x / (HDRColor.peakNits / 10160.0), 0.55)
+                return UInt8(min(235, max(16, (16.0 + 219.0 * u).rounded())))
+            }
+        }
+        return Cache.table
+    }
+
+    /// 256-entry inverse proxy table. Output is P010 (`code10 << 6`) so it can be written
+    /// directly into a 10-bit `x420` plane. The inverse is analytic, not an empirical fit.
+    public static func perceptualProxyToPQ10BitTable() -> [UInt16] {
+        struct Cache {
+            static let table: [UInt16] = (0..<256).map { code8 in
+                if code8 <= 16 { return 64 << 6 }
+                if code8 >= 235 { return 940 << 6 }
+                let u = Double(code8 - 16) / 219.0
+                let x = pow(u, 1.0 / 0.55) * (HDRColor.peakNits / 10160.0)
+                let nits = 160.0 * x / max(1.0 - x, 1e-7)
+                let pq = HDRColor.pqEncodeNormalized(nits: nits)
+                let code10 = min(940, max(64, (pq * 1023.0).rounded()))
+                return UInt16(code10) << 6
+            }
+        }
+        return Cache.table
+    }
+
+    /// P010 luma plane → 8-bit perceptual gamma proxy luma plane.
+    public static func downshiftP010LumaToPerceptualProxy(src: UnsafeRawPointer, srcStride: Int,
+                                                          dst: UnsafeMutableRawPointer, dstStride: Int,
+                                                          width: Int, height: Int) -> Bool {
+        guard srcStride >= width * 2, dstStride >= width else { return false }
+        let table = pq10BitToPerceptualProxyTable()
+        for row in 0..<height {
+            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt16.self)
+            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt8.self)
+            for column in 0..<width {
+                let code10 = Int(min(1023, srcRow[column] >> 6))
+                dstRow[column] = table[code10]
+            }
+        }
+        return true
+    }
+
+    /// 8-bit proxy luma → P010 luma using the analytic inverse LUT.
+    public static func upshiftPerceptualProxyLumaToP010(src: UnsafeRawPointer, srcStride: Int,
+                                                        dst: UnsafeMutableRawPointer, dstStride: Int,
+                                                        width: Int, height: Int) -> Bool {
+        guard srcStride >= width, dstStride >= width * 2 else { return false }
+        let table = perceptualProxyToPQ10BitTable()
+        for row in 0..<height {
+            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt8.self)
+            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt16.self)
+            for column in 0..<width {
+                dstRow[column] = table[Int(srcRow[column])]
+            }
+        }
+        return true
+    }
+
+    /// 8-bit proxy `420v` → 10-bit `x420`. Luma uses the inverse perceptual LUT; chroma
+    /// is zero-extended and shifted left by 8 so legal mid-grey stays `512 << 6`.
+    public static func upshiftPerceptualProxyToP010(src: CVPixelBuffer, to dst: CVPixelBuffer) -> Bool {
+        guard CVPixelBufferGetWidth(src) == CVPixelBufferGetWidth(dst),
+              CVPixelBufferGetHeight(src) == CVPixelBufferGetHeight(dst),
+              UInt32(CVPixelBufferGetPixelFormatType(src)) == eightBit420v,
+              UInt32(CVPixelBufferGetPixelFormatType(dst)) == tenBit420v else { return false }
+        let width = CVPixelBufferGetWidth(src)
+        let height = CVPixelBufferGetHeight(src)
+        CVPixelBufferLockBaseAddress(src, .readOnly)
+        CVPixelBufferLockBaseAddress(dst, [])
+        defer {
+            CVPixelBufferUnlockBaseAddress(dst, [])
+            CVPixelBufferUnlockBaseAddress(src, .readOnly)
+        }
+        guard let srcLuma = CVPixelBufferGetBaseAddressOfPlane(src, 0),
+              let dstLuma = CVPixelBufferGetBaseAddressOfPlane(dst, 0),
+              let srcChroma = CVPixelBufferGetBaseAddressOfPlane(src, 1),
+              let dstChroma = CVPixelBufferGetBaseAddressOfPlane(dst, 1) else { return false }
+        let lumaOK = upshiftPerceptualProxyLumaToP010(
+            src: srcLuma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 0),
+            dst: dstLuma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 0),
+            width: width, height: height)
+        let chromaOK = upshiftEightBitChromaToP010(
+            src: srcChroma, srcStride: CVPixelBufferGetBytesPerRowOfPlane(src, 1),
+            dst: dstChroma, dstStride: CVPixelBufferGetBytesPerRowOfPlane(dst, 1),
+            width: width, height: height / 2)
+        return lumaOK && chromaOK
+    }
+
+    /// 8-bit interleaved chroma → P010 chroma. `code8 << 8` restores legal 10-bit mid-grey
+    /// 128 to `128 << 8 = 32768 = (512 << 6)`; the higher two bits are intentionally zero.
+    public static func upshiftEightBitChromaToP010(src: UnsafeRawPointer, srcStride: Int,
+                                                   dst: UnsafeMutableRawPointer, dstStride: Int,
+                                                   width: Int, height: Int) -> Bool {
+        guard srcStride >= width, dstStride >= width * 2 else { return false }
+        let shift = SIMD16<UInt16>(repeating: 8)
+        for row in 0..<height {
+            let srcRow = src.advanced(by: row * srcStride).assumingMemoryBound(to: UInt8.self)
+            let dstRow = dst.advanced(by: row * dstStride).assumingMemoryBound(to: UInt16.self)
+            var column = 0
+            while column + 16 <= width {
+                let bytes = UnsafeRawPointer(srcRow.advanced(by: column))
+                    .loadUnaligned(as: SIMD16<UInt8>.self)
+                let samples = SIMD16<UInt16>(truncatingIfNeeded: bytes) &<< shift
+                UnsafeMutableRawPointer(dstRow.advanced(by: column))
+                    .storeBytes(of: samples, toByteOffset: 0, as: SIMD16<UInt16>.self)
+                column += 16
+            }
+            while column < width {
+                dstRow[column] = UInt16(srcRow[column]) << 8
+                column += 1
+            }
+        }
+        return true
+    }
+}

```

### New test file: `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`

```diff
diff --git a/Tests/FramePlanningTests/FrameGenerationSourceTests.swift b/Tests/FramePlanningTests/FrameGenerationSourceTests.swift
new file mode 100644
index 0000000..eb6a963
--- /dev/null
+++ b/Tests/FramePlanningTests/FrameGenerationSourceTests.swift
@@ -0,0 +1,230 @@
+import XCTest
+import CoreVideo
+@testable import FramePlanning
+
+final class FrameGenerationSourceTests: XCTestCase {
+    func testRendererSourceFormatsAreSupported() {
+        XCTAssertTrue(FrameGenerationSource.isSupported(FrameGenerationSource.eightBit420v))
+        XCTAssertTrue(FrameGenerationSource.isSupported(FrameGenerationSource.tenBit420v))
+        XCTAssertFalse(FrameGenerationSource.isSupported(0))
+    }
+
+    func testTenBitHDRSourceNeedsEightBitDownshift() {
+        XCTAssertFalse(FrameGenerationSource.needsDownshift(FrameGenerationSource.eightBit420v))
+        XCTAssertTrue(FrameGenerationSource.needsDownshift(FrameGenerationSource.tenBit420v))
+    }
+
+    func testTenBitLimitedRangeMapsToEightBitLimitedRange() {
+        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 64), 16)
+        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 512), 128)
+        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 940), 235)
+    }
+
+    func testTenBitDownshiftRoundsInsteadOfTruncating() {
+        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 66), 17)
+        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 67), 17)
+        XCTAssertEqual(FrameGenerationSource.eightBitCode(fromTenBitCode: 69), 17)
+    }
+
+    func testSIMDConversionMatchesRoundedCodeForAllTenBitCodes() {
+        var src = [UInt16](repeating: 0, count: 1024)
+        var dst = [UInt8](repeating: 0, count: 1024)
+        for code in 0..<1024 { src[code] = UInt16(code) << 6 }
+        src.withUnsafeBufferPointer { srcBuffer in
+            dst.withUnsafeMutableBufferPointer { dstBuffer in
+                FrameGenerationSource.downshiftP010Samples(
+                    src: srcBuffer.baseAddress!, dst: dstBuffer.baseAddress!, count: 1024)
+            }
+        }
+        for code in 0..<1024 {
+            XCTAssertEqual(dst[code], FrameGenerationSource.eightBitCode(fromTenBitCode: UInt16(code)))
+        }
+    }
+
+    func testSIMDPlaneDownshiftRounds() {
+        let src: [UInt16] = [65 << 6, 66 << 6, 940 << 6]
+        var dst = [UInt8](repeating: 0, count: 3)
+        let ok = src.withUnsafeBytes { srcBytes in
+            dst.withUnsafeMutableBytes { dstBytes in
+                FrameGenerationSource.downshiftP010Plane(
+                    src: srcBytes.baseAddress!, srcStride: 6,
+                    dst: dstBytes.baseAddress!, dstStride: 3,
+                    width: 3, height: 1)
+            }
+        }
+        XCTAssertTrue(ok)
+        XCTAssertEqual(dst, [16, 17, 235])
+    }
+
+    func testInterleavedChromaPlaneUsesFullInterleavedRowWidth() {
+        let frameWidth = 6
+        let frameHeight = 4
+        XCTAssertEqual(FrameGenerationSource.p010SamplesPerRow(plane: 1, width: frameWidth), 6)
+        XCTAssertEqual(FrameGenerationSource.p010Rows(plane: 1, height: frameHeight), 2)
+    }
+
+    func testInterleavedChromaPlaneConvertsEveryCbCrSample() {
+        let frameWidth = 6
+        let frameHeight = 4
+        let samplesPerRow = FrameGenerationSource.p010SamplesPerRow(plane: 1, width: frameWidth)
+        let rows = FrameGenerationSource.p010Rows(plane: 1, height: frameHeight)
+        let src: [UInt16] = [
+            64 << 6, 512 << 6, 940 << 6, 66 << 6, 512 << 6, 940 << 6,
+            512 << 6, 64 << 6, 512 << 6, 940 << 6, 66 << 6, 512 << 6,
+        ]
+        var dst = [UInt8](repeating: 0, count: samplesPerRow * rows)
+        let ok = src.withUnsafeBytes { srcBytes in
+            dst.withUnsafeMutableBytes { dstBytes in
+                FrameGenerationSource.downshiftP010Plane(
+                    src: srcBytes.baseAddress!, srcStride: samplesPerRow * 2,
+                    dst: dstBytes.baseAddress!, dstStride: samplesPerRow,
+                    width: samplesPerRow, height: rows)
+            }
+        }
+        XCTAssertTrue(ok)
+        XCTAssertEqual(dst, [16, 128, 235, 17, 128, 235,
+                             128, 16, 128, 235, 17, 128])
+    }
+
+    func testSIMDPlaneDownshiftRespectsStrides() {
+        let srcStride = 8
+        let dstStride = 5
+        var src = [UInt16](repeating: 0, count: srcStride * 3)
+        src[0] = 64 << 6
+        src[4 + 1] = 940 << 6
+        src[8 + 2] = 512 << 6
+        var dst = [UInt8](repeating: 0xff, count: dstStride * 3)
+
+        src.withUnsafeBytes { srcBytes in
+            dst.withUnsafeMutableBytes { dstBytes in
+                XCTAssertTrue(FrameGenerationSource.downshiftP010Plane(
+                    src: srcBytes.baseAddress!, srcStride: srcStride,
+                    dst: dstBytes.baseAddress!, dstStride: dstStride,
+                    width: 3, height: 3))
+            }
+        }
+
+        XCTAssertEqual(Array(dst[0..<3]), [16, 0, 0])
+        XCTAssertEqual(Array(dst[5..<8]), [0, 235, 0])
+        XCTAssertEqual(Array(dst[10..<13]), [0, 0, 128])
+    }
+
+    func testHUDDoesNotHideFrameGenerationInHDR() {
+        XCTAssertTrue(FrameGenerationPlan.isHUDActive(enabled: true, refreshHz: 120, hdr: true))
+        XCTAssertFalse(FrameGenerationPlan.isHUDActive(enabled: true, refreshHz: 60, hdr: true))
+    }
+
+
+    func testPerceptualProxyForwardTableIsMonotonicAndClamped() {
+        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
+        XCTAssertEqual(table.count, 1024)
+        XCTAssertEqual(table[0], 16)
+        XCTAssertEqual(table[64], 16)
+        XCTAssertEqual(table[940], 235)
+        XCTAssertEqual(table[1023], 235)
+        for code in 1..<1024 {
+            XCTAssertGreaterThanOrEqual(table[code], table[code - 1])
+        }
+    }
+
+    func testPerceptualProxyExpandsZeroTo203Nits() {
+        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
+        let paperWhiteCode = Int((HDRColor.pqEncodeNormalized(nits: 203.0) * 1023.0).rounded())
+        let levels = Set(table[0...paperWhiteCode])
+        XCTAssertGreaterThanOrEqual(levels.count, 155)
+    }
+
+
+    func testPerceptualProxyRoundTripErrorIsLimitedByEightBitBinning() {
+        // The user-specified curve maps up to 23 adjacent 10-bit PQ codes into one 8-bit
+        // proxy bin. No single-valued inverse can recover all codes in that bin within
+        // 2 LSBs; the analytic inverse is accurate to 12 LSBs worst case and paper white
+        // is within 1 LSB. This test documents the achievable bound instead of hiding it.
+        let forward = FrameGenerationSource.pq10BitToPerceptualProxyTable()
+        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
+        var worst = 0
+        var binWidth = 0
+        var counts = [Int: Int]()
+        for code in 64...940 {
+            let proxy = Int(forward[code])
+            counts[proxy, default: 0] += 1
+            worst = max(worst, abs(Int(inverse[proxy] >> 6) - code))
+        }
+        binWidth = counts.values.max() ?? 0
+        XCTAssertLessThanOrEqual(binWidth, 23)
+        XCTAssertLessThanOrEqual(worst, 12)
+
+        let paperWhiteCode = Int((HDRColor.pqEncodeNormalized(nits: 203.0) * 1023.0).rounded())
+        let restored = Int(inverse[Int(forward[paperWhiteCode])] >> 6)
+        XCTAssertLessThanOrEqual(abs(restored - paperWhiteCode), 1)
+    }
+
+    func testEightBitChromaUpshiftZeroExtendsAndShiftsEightBits() {
+        let source: [UInt8] = [16, 128, 235]
+        var destination = [UInt16](repeating: 0, count: source.count)
+        source.withUnsafeBytes { src in
+            destination.withUnsafeMutableBytes { dst in
+                XCTAssertTrue(FrameGenerationSource.upshiftEightBitChromaToP010(
+                    src: src.baseAddress!, srcStride: source.count,
+                    dst: dst.baseAddress!, dstStride: source.count * 2,
+                    width: source.count, height: 1))
+            }
+        }
+        XCTAssertEqual(destination, [16 << 8, 128 << 8, 235 << 8])
+    }
+
+    func testPerceptualProxyLumaPlaneDownshiftUsesLookup() {
+        let table = FrameGenerationSource.pq10BitToPerceptualProxyTable()
+        let source: [UInt16] = [64 << 6, 512 << 6, 940 << 6, 1023 << 6]
+        var destination = [UInt8](repeating: 0, count: source.count)
+        source.withUnsafeBytes { src in
+            destination.withUnsafeMutableBytes { dst in
+                XCTAssertTrue(FrameGenerationSource.downshiftP010LumaToPerceptualProxy(
+                    src: src.baseAddress!, srcStride: source.count * 2,
+                    dst: dst.baseAddress!, dstStride: source.count,
+                    width: source.count, height: 1))
+            }
+        }
+        XCTAssertEqual(destination, [table[64], table[512], table[940], table[1023]])
+    }
+
+    func testPerceptualProxyBufferUpshiftRestoresLumaAndChroma() {
+        let width = 2
+        let height = 2
+        var proxy: CVPixelBuffer?
+        let proxyStatus = CVPixelBufferCreate(
+            kCFAllocatorDefault, width, height,
+            FrameGenerationSource.eightBit420v, nil, &proxy)
+        XCTAssertEqual(proxyStatus, kCVReturnSuccess)
+        var destination: CVPixelBuffer?
+        let destinationStatus = CVPixelBufferCreate(
+            kCFAllocatorDefault, width, height,
+            FrameGenerationSource.tenBit420v, nil, &destination)
+        XCTAssertEqual(destinationStatus, kCVReturnSuccess)
+        guard let proxy, let destination else { return }
+
+        CVPixelBufferLockBaseAddress(proxy, [])
+        if let luma = CVPixelBufferGetBaseAddressOfPlane(proxy, 0) {
+            for x in 0..<width { luma.assumingMemoryBound(to: UInt8.self)[x] = 176 }
+        }
+        if let chroma = CVPixelBufferGetBaseAddressOfPlane(proxy, 1) {
+            for x in 0..<width { chroma.assumingMemoryBound(to: UInt8.self)[x] = 128 }
+        }
+        CVPixelBufferUnlockBaseAddress(proxy, [])
+
+        XCTAssertTrue(FrameGenerationSource.upshiftPerceptualProxyToP010(
+            src: proxy, to: destination))
+
+        let inverse = FrameGenerationSource.perceptualProxyToPQ10BitTable()
+        CVPixelBufferLockBaseAddress(destination, .readOnly)
+        defer { CVPixelBufferUnlockBaseAddress(destination, .readOnly) }
+        let luma = CVPixelBufferGetBaseAddressOfPlane(destination, 0)?
+            .assumingMemoryBound(to: UInt16.self)
+        let chroma = CVPixelBufferGetBaseAddressOfPlane(destination, 1)?
+            .assumingMemoryBound(to: UInt16.self)
+        XCTAssertNotNil(luma)
+        XCTAssertNotNil(chroma)
+        XCTAssertEqual(luma?[0], inverse[176])
+        XCTAssertEqual(chroma?[0], UInt16(128) << 8)
+    }
+}

```

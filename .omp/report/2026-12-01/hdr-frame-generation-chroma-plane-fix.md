🥷 # HDR 帧生成色度平面修复报告

Date: 2026-12-01 · Status: draft · HEAD: `161be7e` · 工作区未提交

## 1. 结论

HDR 帧生成的首次实机失败已经由用户截图锁定根因。问题在 `x420` / `420v` Plane 1 的交错色度行宽计算：Plane 1 每行有 960 个 CbCr 像素对，也就是 1920 个交错 `UInt16` 采样点，`bytesPerRow` 为 3840。上一版 `downshiftTenBit420v` 对 Plane 1 传入 `width / 2`，即 960，只转换了左半屏对应的色度采样，右半屏保持为 0，表现为从 `x = 960` 垂直切开，右半屏纯荧光绿，左半屏与 120 FPS 插帧正常。

本轮只修这个色度平面宽度错误，并补上对应回归测试。SDR `d25cda2`、帧生成调度 `e335162`、已封板 HDR 渲染 `161be7e` 均未改动。

当前状态：

- 根因：已由用户实机截图锁定
- 修复：完成
- 单元测试：通过
- `git diff --check`：干净
- 重签打包：完成，`build/PS5Stream.app` build 57
- 真机复验：待用户执行
- 是否已提交：否

## 2. 失败现象与根因

用户提供的实机结论：

- 右半屏从 `x = 960` 垂直切开，变成纯荧光绿。
- 左半屏画面正常。
- 120 FPS 插帧正常，说明调度、PTS、VT 调用链路本身没有整体失效。
- 症状只落在 UV 平面右半部分。

根因链路：

1. `x420` 和 `420v` 的 Plane 0 是 luma，1920 个样本一行。
2. Plane 1 是 CbCr 交错平面，960 个像素对一行。
3. 每个像素对包含 Cb 和 Cr 两个 16-bit 样本，所以 Plane 1 每行是 1920 个 `UInt16` 样本。
4. `kCVPixelBufferGetBytesPerRowOfPlane(plane: 1)` 实测或推断为 3840 字节。
5. 旧代码用 `let pixels = plane == 0 ? width : width / 2` 作为 `downshiftP010Plane` 的 `width` 参数。
6. Plane 1 只转换了 960 个样本，也就是左半屏色度。
7. 右半屏色度留在 destination buffer 的初始值 0，得到 `Cb = 0, Cr = 0`，显示为荧光绿。

这不是 Renderer 色彩矩阵问题，也不是 VT 附件问题，也不是 HDR EDR 路径问题。

## 3. 修复内容

### 3.1 `Sources/PS5Stream/FrameInterpolator.swift`

- `chromaScratch` 容量从 `960 * 540` 改为 `p010ScratchCapacity(plane: 1, width: 1920, height: 1080)`，即 `1920 * 540`。
- `downshiftTenBit420v` 不再用 `width / 2` 作为 Plane 1 的行宽。
- 两个 plane 的每行样本数统一由 `p010SamplesPerRow(plane:width:)` 给出：
  - Plane 0：`1920` 个 Y 样本
  - Plane 1：`1920` 个交错 Cb/Cr 样本
- 行数统一由 `p010Rows(plane:height:)` 给出：
  - Plane 0：`1080`
  - Plane 1：`540`
- vImage 转换继续使用 rounded LUT，不做截断。

### 3.2 `Sources/FramePlanning/FrameGenerationSource.swift`

新增三个纯函数，供生产和测试共用：

- `p010SamplesPerRow(plane:width:)`
- `p010Rows(plane:height:)`
- `p010ScratchCapacity(plane:width:height:)`

这些函数把 P010 plane 几何从调用点移出，避免再次把色度像素数误当成色度样本数。

### 3.3 `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`

新增两项 RED→GREEN 测试：

1. `testInterleavedChromaPlaneUsesFullInterleavedRowWidth`
   - 以 `frameWidth = 6`、`frameHeight = 4` 模拟 Plane 1。
   - 断言每行样本数为 `6`，行数为 `2`，scratch 容量为 `12`。

2. `testInterleavedChromaPlaneConvertsEveryCbCrSample`
   - 模拟两行完整交错 CbCr，每行 6 个 `UInt16` 样本。
   - 覆盖左右两半的 Cb/Cr 样本。
   - 断言右半行不会被遗漏成 0。
   - 测试输出为 `[16, 128, 235, 17, 128, 235, 128, 16, 128, 235, 17, 128]`。

RED 阶段原因是 `FrameGenerationSource` 没有这三个几何 helper，编译失败符合预期。GREEN 阶段在加入 helper 后，10 项 `FrameGenerationSourceTests` 全部通过。

## 4. 本轮没有改动的内容

按用户要求，以下内容保持不变：

- SDR Clear 基线 `d25cda2`
- 帧生成调度 `e335162`
- 已封板 HDR 渲染 `161be7e`
- `Renderer.describe()` 的 8-bit 和 10-bit limited-range 归一化逻辑
- VideoToolbox 帧生成调度、队列上限、_real only_ 补帧策略
- HDR EDR metadata 和 PQ 域 shader 路径
- 附件复制与附件校验逻辑

## 5. 验证记录

已执行：

```text
swift test
```

结果：

- 58 个 XCTest 通过，0 失败
- 17 个 Swift Testing 通过，0 失败
- `FrameGenerationSourceTests` 10 项通过

已执行：

```text
git diff --check
```

结果：干净。

已执行：

```text
Tools/make-app.sh
```

结果：

- Build complete
- 重新签名 `build/PS5Stream.app`
- build number 57

进程检查：

```text
pgrep -fl PS5Stream
```

打包前后均有一个仍在运行的 HDR 会话：

```text
PID 66576 /Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay/build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 --hdr
```

该进程未在本次操作中杀掉。真机复验前需要退出它，避免继续连到旧进程或旧图像。

## 6. 真机复验清单

用户需要在 build 57 上确认：

1. 退出 PID 66576 或当前 PS5Stream 窗口。
2. 重新打开 `build/PS5Stream.app`。
3. 连接真实 PS5，开启 HDR10。
4. 打开 `Frame generation (60→120)`。
5. 确认：
   - 右半屏不再纯荧光绿。
   - 左右半屏颜色一致。
   - 暗部和高光与 `161be7e` 一致。
   - 无横向色度错位。
   - 稳定 `118–120 FPS`。
   - 日志中 `fi: interpolated ... attachments ok` 正常出现。
6. 通过后再提交。未通过则继续保留工作区，不提交。

## 7. 当前完整代码 diff

以下 diff 基于 HEAD `161be7e`。包含当前工作区中所有代码、测试和设计文档改动。旧的截图目录 `.omp/report/2026-12-01/hdr-pq-green/` 与报告文件本身不纳入代码 diff。

### 7.1 Tracked diff

```diff
Sources/FramePlanning/FrameGenerationPlan.swift |   7 ++
Sources/PS5Stream/FrameInterpolator.swift       | 114 +++++++++++++++++++-----
Sources/PS5Stream/Renderer.swift                |   3 +-
Sources/PS5Stream/SettingsPanel.swift           |   4 +-
4 files changed, 105 insertions(+), 23 deletions(-)

diff --git a/Sources/FramePlanning/FrameGenerationPlan.swift b/Sources/FramePlanning/FrameGenerationPlan.swift
--- a/Sources/FramePlanning/FrameGenerationPlan.swift
+++ b/Sources/FramePlanning/FrameGenerationPlan.swift
@@ -20,6 +20,13 @@ public struct FrameGenerationPlan {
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
 
diff --git a/Sources/PS5Stream/FrameInterpolator.swift b/Sources/PS5Stream/FrameInterpolator.swift
--- a/Sources/PS5Stream/FrameInterpolator.swift
+++ b/Sources/PS5Stream/FrameInterpolator.swift
@@ -1,3 +1,4 @@
+import Accelerate
 import CoreMedia
 import CoreVideo
 import Foundation
@@ -38,6 +39,8 @@ final class FrameInterpolator {
     private var active = false
     private var lastPairLogAt: CFTimeInterval = 0
     private(set) var lastLatencyMs: Double = 0
+
+    private var lastAttachmentLogAt: CFTimeInterval = 0
     private var queuedFrame: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval, receivedAt: CFTimeInterval)?
     private var queuedPrevious: (buffer: CVPixelBuffer, pts: CMTime, decodedAt: CFTimeInterval)?
 
@@ -45,6 +48,11 @@ final class FrameInterpolator {
     private let height = 1080
     private let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
 
+    private var lumaScratch = [UInt16](repeating: 0, count: 1920 * 1080)
+    private var chromaScratch = [UInt16](
+        repeating: 0,
+        count: FrameGenerationSource.p010ScratchCapacity(plane: 1, width: 1920, height: 1080))
+
     var isActive: Bool {
         lock.lock()
         defer { lock.unlock() }
@@ -61,7 +69,7 @@ final class FrameInterpolator {
         isActive
             && CVPixelBufferGetWidth(pixelBuffer) == width
             && CVPixelBufferGetHeight(pixelBuffer) == height
-            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
     }
 
     @discardableResult
@@ -177,7 +185,7 @@ final class FrameInterpolator {
     private func canAcceptLocked(_ pixelBuffer: CVPixelBuffer) -> Bool {
         CVPixelBufferGetWidth(pixelBuffer) == width
             && CVPixelBufferGetHeight(pixelBuffer) == height
-            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
     }
 
     private func process(_ pixelBuffer: CVPixelBuffer, pts: CMTime,
@@ -202,7 +210,7 @@ final class FrameInterpolator {
             self.previousPTS = pts
             lastDecodeAt = decodedAt
             lock.unlock()
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -217,12 +225,12 @@ final class FrameInterpolator {
         guard FrameGenerationPlan.shouldInterpolate(previous: previousPTS?.seconds ?? decodedAt - gap,
                                                      current: decodedAt,
                                                      sad: sad) else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
         guard let destination = destinationBuffer() else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -241,7 +249,7 @@ final class FrameInterpolator {
                 interpolationPhase: [0.5],
                 destinationFrames: [destinationFrame]),
               let processor = currentProcessor() else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -257,17 +265,27 @@ final class FrameInterpolator {
             self.onTiming?(ms)
             if error == nil, stillCurrent {
                 self.copyAttachments(from: sourceForCompare, to: destination)
+                let attachmentsValid = self.colorAttachmentsMatch(sourceForCompare, destination)
+                if !attachmentsValid && CACurrentMediaTime() - self.lastAttachmentLogAt > 5 {
+                    self.lastAttachmentLogAt = CACurrentMediaTime()
+                    print("fi: warning: VT output colour attachments differ from source")
+                }
                 let now = CACurrentMediaTime()
                 if now - self.lastPairLogAt > 5 {
                     self.lastPairLogAt = now
-                    print(String(format: "fi: interpolated %.2f ms (sad %.3f)", ms, sad))
+                    print(String(format: "fi: interpolated %.2f ms (sad %.3f, attachments %@)",
+                                 ms, sad, attachmentsValid ? "ok" : "mismatch"))
+                }
+                if attachmentsValid {
+                    self.onOutput?(Output(interpolated: destination, real: pixelBuffer,
+                                          interpolatedPTS: destinationPTS, realPTS: pts,
+                                          realReceivedAt: receivedAt))
+                } else {
+                    self.onRealOnly?(pixelBuffer, pts, receivedAt)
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
@@ -345,12 +363,16 @@ final class FrameInterpolator {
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
@@ -362,11 +384,50 @@ final class FrameInterpolator {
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
+            let ok: Bool
+            if plane == 0 {
+                ok = FrameGenerationSource.downshiftP010Plane(
+                    src: src, srcStride: CVPixelBufferGetBytesPerRowOfPlane(source, plane),
+                    dst: dst, dstStride: CVPixelBufferGetBytesPerRowOfPlane(destination, plane),
+                    width: samplesPerRow, height: rows, scratch: &lumaScratch)
+            } else {
+                ok = FrameGenerationSource.downshiftP010Plane(
+                    src: src, srcStride: CVPixelBufferGetBytesPerRowOfPlane(source, plane),
+                    dst: dst, dstStride: CVPixelBufferGetBytesPerRowOfPlane(destination, plane),
+                    width: samplesPerRow, height: rows, scratch: &chromaScratch)
+            }
+            guard ok else { return false }
+        }
+        return true
+    }
+
     private func copy420(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
         guard CVPixelBufferGetPixelFormatType(source) == format,
               CVPixelBufferGetPixelFormatType(destination) == format else { return false }
@@ -391,19 +452,32 @@ final class FrameInterpolator {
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
```

### 7.2 New file: `Sources/FramePlanning/FrameGenerationSource.swift`

```diff
@@ -0,0 +1,102 @@
+import Accelerate
+import Foundation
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
+    public static func p010ScratchCapacity(plane: Int, width: Int, height: Int) -> Int {
+        p010SamplesPerRow(plane: plane, width: width) * p010Rows(plane: plane, height: height)
+    }
+
+    /// Rounded limited-range mapping from a 10-bit code to an 8-bit code.
+    public static func eightBitCode(fromTenBitCode code: UInt16) -> UInt8 {
+        UInt8(min(255, (UInt32(code) + 2) / 4))
+    }
+
+    private static let cachedScaledEightBitTable: [UInt16] = {
+        var table = [UInt16](repeating: 0, count: 1 << 16)
+        for sample in 0..<table.count {
+            let code = eightBitCode(fromTenBitCode: UInt16(sample >> 6))
+            table[sample] = UInt16(code) * 257
+        }
+        return table
+    }()
+
+    /// 16→16 LUT for vImage: maps P010 samples to `8-bit code * 257`, so the following
+    /// 16U→8U conversion returns the rounded 8-bit code without truncation bias.
+    public static func p010ToScaledEightBitTable() -> [UInt16] {
+        cachedScaledEightBitTable
+    }
+
+    /// Scalar reference path used by the stride unit test and as a fallback if vImage is absent.
+    public static func downshiftPlane(src: UnsafeRawPointer, srcStride: Int,
+                                      dst: UnsafeMutableRawPointer, dstStride: Int,
+                                      width: Int, height: Int) {
+        guard srcStride >= width * 2, dstStride >= width else { return }
+        for row in 0..<height {
+            let srcRow = src.advanced(by: row * srcStride)
+            let dstRow = dst.advanced(by: row * dstStride)
+            for column in 0..<width {
+                let sample = srcRow.load(fromByteOffset: column * 2, as: UInt16.self)
+                dstRow.storeBytes(of: eightBitCode(fromTenBitCode: sample >> 6),
+                                  toByteOffset: column, as: UInt8.self)
+            }
+        }
+    }
+
+    /// Vectorized P010-plane downshift through vImage. The scratch buffer must hold at least
+    /// `width * height` 16-bit samples; reusing it avoids allocating on the decode thread.
+    public static func downshiftP010Plane(src: UnsafeRawPointer, srcStride: Int,
+                                          dst: UnsafeMutableRawPointer, dstStride: Int,
+                                          width: Int, height: Int,
+                                          scratch: inout [UInt16]) -> Bool {
+        guard srcStride >= width * 2, dstStride >= width,
+              scratch.count >= width * height else { return false }
+        let table = p010ToScaledEightBitTable()
+        let flags = vImage_Flags(kvImageNoFlags)
+        var srcBuffer = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src),
+                                      height: vImagePixelCount(height),
+                                      width: vImagePixelCount(width),
+                                      rowBytes: srcStride)
+        var dstBuffer = vImage_Buffer(data: dst, height: vImagePixelCount(height),
+                                      width: vImagePixelCount(width), rowBytes: dstStride)
+        return scratch.withUnsafeMutableBytes { scratchBytes in
+            var scratchBuffer = vImage_Buffer(data: scratchBytes.baseAddress!,
+                                              height: vImagePixelCount(height),
+                                              width: vImagePixelCount(width),
+                                              rowBytes: width * 2)
+            let lutStatus = table.withUnsafeBufferPointer { tableBuffer in
+                vImageLookupTable_Planar16(&srcBuffer, &scratchBuffer,
+                                           tableBuffer.baseAddress!, flags)
+            }
+            guard lutStatus == kvImageNoError else { return false }
+            let convertStatus = vImageConvert_Planar16UtoPlanar8_dithered(
+                &scratchBuffer, &dstBuffer, Int32(kvImageConvert_DitherNone), flags)
+            return convertStatus == kvImageNoError
+        }
+    }
+}
```

### 7.3 New file: `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`

```diff
@@ -0,0 +1,115 @@
+import XCTest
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
+    func testP010LookupTableFeedsVImageConversion() {
+        let table = FrameGenerationSource.p010ToScaledEightBitTable()
+        XCTAssertEqual(table[64 << 6], 16 * 257)
+        XCTAssertEqual(table[65 << 6], 16 * 257)
+        XCTAssertEqual(table[940 << 6], 235 * 257)
+    }
+
+    func testVImagePlaneDownshiftRoundsUsingLUT() {
+        var src: [UInt16] = [65 << 6, 66 << 6, 940 << 6]
+        var dst = [UInt8](repeating: 0, count: 3)
+        var scratch = [UInt16](repeating: 0, count: 3)
+        let ok = src.withUnsafeBytes { srcBytes in
+            dst.withUnsafeMutableBytes { dstBytes in
+                FrameGenerationSource.downshiftP010Plane(
+                    src: srcBytes.baseAddress!, srcStride: 6,
+                    dst: dstBytes.baseAddress!, dstStride: 3,
+                    width: 3, height: 1, scratch: &scratch)
+            }
+        }
+        XCTAssertTrue(ok)
+        XCTAssertEqual(dst, [16, 17, 235])
+    }
+
+    func testInterleavedChromaPlaneUsesFullInterleavedRowWidth() {
+        let frameWidth = 6
+        let frameHeight = 4
+        let samplesPerRow = FrameGenerationSource.p010SamplesPerRow(plane: 1, width: frameWidth)
+        let rows = FrameGenerationSource.p010Rows(plane: 1, height: frameHeight)
+        let capacity = FrameGenerationSource.p010ScratchCapacity(
+            plane: 1, width: frameWidth, height: frameHeight)
+        XCTAssertEqual(samplesPerRow, 6)
+        XCTAssertEqual(rows, 2)
+        XCTAssertEqual(capacity, 12)
+    }
+
+    func testInterleavedChromaPlaneConvertsEveryCbCrSample() {
+        let frameWidth = 6
+        let frameHeight = 4
+        let samplesPerRow = FrameGenerationSource.p010SamplesPerRow(plane: 1, width: frameWidth)
+        let rows = FrameGenerationSource.p010Rows(plane: 1, height: frameHeight)
+        var scratch = [UInt16](repeating: 0, count: FrameGenerationSource.p010ScratchCapacity(
+            plane: 1, width: frameWidth, height: frameHeight))
+        var src: [UInt16] = [
+            64 << 6, 512 << 6, 940 << 6, 66 << 6, 512 << 6, 940 << 6,
+            512 << 6, 64 << 6, 512 << 6, 940 << 6, 66 << 6, 512 << 6,
+        ]
+        var dst = [UInt8](repeating: 0, count: samplesPerRow * rows)
+        let ok = src.withUnsafeBytes { srcBytes in
+            dst.withUnsafeMutableBytes { dstBytes in
+                FrameGenerationSource.downshiftP010Plane(
+                    src: srcBytes.baseAddress!, srcStride: samplesPerRow * 2,
+                    dst: dstBytes.baseAddress!, dstStride: samplesPerRow,
+                    width: samplesPerRow, height: rows, scratch: &scratch)
+            }
+        }
+        XCTAssertTrue(ok)
+        XCTAssertEqual(dst, [16, 128, 235, 17, 128, 235,
+                             128, 16, 128, 235, 17, 128])
+    }
+
+    func testDownshiftPlaneRespectsStrides() {
+        let srcStride = 8
+        let dstStride = 5
+        var src = [UInt16](repeating: 0, count: srcStride * 3)
+        src[0] = 64 << 6       // Y黑 = 16
+        src[4 + 1] = 940 << 6  // Y白 = 235
+        src[8 + 2] = 512 << 6  // C中性 = 128
+        var dst = [UInt8](repeating: 0xff, count: dstStride * 3)
+
+        src.withUnsafeBytes { srcBytes in
+            dst.withUnsafeMutableBytes { dstBytes in
+                FrameGenerationSource.downshiftPlane(
+                    src: srcBytes.baseAddress!, srcStride: srcStride,
+                    dst: dstBytes.baseAddress!, dstStride: dstStride,
+                    width: 3, height: 3)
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
+}
```

### 7.4 New file: `docs/superpowers/specs/2026-12-01-hdr-frame-generation-design.md`

```diff
@@ -0,0 +1,33 @@
+# HDR Frame Generation Design — 2026-12-01
+
+Status: approved by user in-session.
+
+## Intent
+
+Add 60→120 fps frame generation to HDR10 streams without changing the SDR Clear shader, the SDR dark-floor tests, or the existing frame-generation scheduler.
+
+## Constraints
+
+- `VTLowLatencyFrameInterpolationConfiguration` on this Mac accepts only 1920×1080 8-bit `420v`; HDR decode produces 10-bit `x420`.
+- The user requires rounded (not truncating) 10→8 mapping, vectorized conversion through Metal or vImage, explicit validation of PQ/Rec.2020 attachments on the VT output buffer, and correct 8-bit/10-bit limited-range normalization in the renderer.
+- No commit until visual real-device verification.
+
+## Approach
+
+Reuse the existing VideoToolbox low-latency interpolator. Before submission, convert each 10-bit `x420` source frame to 8-bit `420v` using a rounded, limited-range LUT executed by vImage. Copy HDR color attachments (matrix, transfer, primaries, chroma siting, mastering and content-light metadata) onto the proxy source and the VT destination buffer. The generated frame is an 8-bit PQ proxy; the real frame keeps its original 10-bit buffer. `Renderer.describe()` already selects 8-bit or 10-bit range constants from the pixel format and chooses the PQ shader path from the transfer attachment, so no shader change is needed.
+
+Alternatives rejected: a new Metal HDR temporal interpolator would touch more of the render pipeline and has no measured benefit over the existing VT path; truncating 10→8 was rejected because it biases dark gradients.
+
+## Files
+
+- `Sources/FramePlanning/FrameGenerationSource.swift`: format support and table LUT.
+- `Sources/PS5Stream/FrameInterpolator.swift`: accept `x420`, vImage downshift, attachment validation.
+- `Sources/PS5Stream/Renderer.swift`: HUD shows frame generation in HDR.
+- `Sources/PS5Stream/SettingsPanel.swift`: note reflects SDR/HDR support.
+- `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`: policy and rounding tests.
+
+## Verification
+
+- `swift test --filter FrameGenerationSourceTests` RED→GREEN for rounding/HUD policy.
+- Full `swift test`; `Tools/make-app.sh`.
+- Real PS5 HDR session: 60→120 fps, no brightness flicker, no banding on slow camera motions, dark gradients stable, FI timing logged.
```

## 8. 交付状态

- 报告文件：`.omp/report/2026-12-01/hdr-frame-generation-chroma-plane-fix.md`
- 代码未提交。
- SDR、帧生成调度、HDR 渲染基线未改。
- 等待用户在 build 57 上完成真机复验。

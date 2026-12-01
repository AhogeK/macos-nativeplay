# HDR frame generation: bypass state and SIMD source conversion fix

Date: 2026-12-01 · Status: pending real-device acceptance · Scope: uncommitted working tree

## 1. Purpose

This report is self-contained for review without repository access. It covers the latest HDR frame-generation fixes made after build 57 produced a green screen, then static-menu flicker, then VSync frame-rate loss / tearing. It records the exact code state and the complete uncommitted source diff relative to `HEAD = 161be7e`.

Baselines that must remain unchanged:

- SDR Clear baseline: `d25cda2`.
- Frame-generation scheduling baseline: `e335162`.
- HDR rendering baseline: `161be7e`.

No commit was made for the changes in this report.

## 2. Symptoms addressed

The user observed:

1. Low Latency mode tearing.
2. VSync mode failing to hold 118–120 FPS, dropping to roughly 70–80 FPS.
3. HDR picture softer than SDR frame generation.
4. Ghosting after short static pauses.

The user attributed these to two implementation defects plus an Apple hardware limit:

- A 128 KB `UInt16` LUT plus scratch buffers cost an extra 3–5 ms on the decode thread. VideoToolbox FI itself is ~15.1 ms; total 18–20 ms exceeds the 16.67 ms source-frame budget, so VSync misses the 8.33 ms presentation beat.
- The non-interpolation bypass path did not reliably update `previousBuffer / previousPTS / lastDecodeAt`, so after a 2–3 frame pause the next interpolation compared against an old frame.
- `staticBypass` was incremented before `shouldInterpolate`, counting every bypass instead of only static frames.
- Apple's low-latency frame interpolator only accepts 8-bit `420v`. HDR `x420` must be converted to an 8-bit PQ proxy, so every other displayed frame is quantized/resampled relative to the native 10-bit decoded frame. This is a physical sharpness limit of the Apple API, not a renderer-color bug.

## 3. Changes made

### 3.1 Bypass-state fix

File: `Sources/PS5Stream/FrameInterpolator.swift`

`process(...)` now computes `sad`, calls `FrameGenerationPlan.shouldInterpolate`, and branches before updating frame-generation history:

- On `shouldInterpolate == false`, inside the bypass branch:
  - `previousBuffer = sourceForCompare`
  - `self.previousPTS = pts`
  - `lastDecodeAt = decodedAt`
  - `staticBypass += 1` only when `sad < FrameGenerationPlan.minimumMotionThreshold`
- On interpolation, the same state is updated once before submitting the VideoToolbox job.
- The unconditional `staticBypass` increment before `shouldInterpolate` was removed.
- On all fallback paths, the renderer receives the original `pixelBuffer`, not the 8-bit proxy buffer. This preserves native 10-bit HDR frames when interpolation is skipped.

### 3.2 SIMD source conversion

Files:

- `Sources/FramePlanning/FrameGenerationSource.swift`
- `Sources/PS5Stream/FrameInterpolator.swift`

The 128 KB `p010ToScaledEightBitTable`, vImage conversion, `lumaScratch`, `chromaScratch`, and `Accelerate` import were removed.

P010 stores each 10-bit code as `code << 6`. Conversion now uses `SIMD16<UInt16>`:

```swift
let limited = simd_min(samples, SIMD16<UInt16>(repeating: 1021 << 6))
let rounded = (limited &+ SIMD16<UInt16>(repeating: 128)) &>> SIMD16<UInt16>(repeating: 8)
let bytes = SIMD16<UInt8>(truncatingIfNeeded: rounded)
```

For codes `0...1021`, `(code << 6) + 128` shifted right by 8 is exactly `(code + 2) / 4`. Clamping the sample to `1021 << 6` prevents 16-bit wrap for codes `1022` and `1023`; both saturate to 255. A scalar tail handles counts not divisible by 16.

Chroma Plane 1 remains interleaved Cb/Cr: 960 pixel pairs in a 1920-wide frame occupy 1920 `UInt16` samples per row. `p010SamplesPerRow(plane:width:)` and `p010Rows(plane:height:)` keep that geometry explicit.

### 3.3 Tests

File: `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`

New/updated tests cover:

- supported source formats (`420v`, `x420`),
- limited-range 10→8-bit mapping,
- rounding instead of truncation,
- all `0...1023` 10-bit codes through SIMD conversion,
- full interleaved chroma-row width,
- stride handling,
- HUD visibility for HDR frame generation.

File: `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`

`testStaticFrameBypassesInterpolation` asserts that `sad = 0.0005` bypasses and `sad = minimumMotionThreshold` interpolates.

## 4. Verification

Commands run after the last edit:

- `swift test`: passed.
- `git diff --check`: clean.
- `pgrep -fl PS5Stream` showed stale PID `79823`; it was killed and no process remained.
- `Tools/make-app.sh`: succeeded; `build/PS5Stream.app` build 57 was signed.

Not yet verified: real PS5 HDR10 acceptance with Low Latency off / VSync on. Required acceptance is 118–120 FPS, no tearing, and reduced ghosting. Until that is observed, do not commit.

## 5. Complete uncommitted source diff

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
index 53c5939..5a5846d 100644
--- a/Sources/PS5Stream/FrameInterpolator.swift
+++ b/Sources/PS5Stream/FrameInterpolator.swift
@@ -38,6 +38,12 @@ final class FrameInterpolator {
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
 
@@ -61,7 +67,7 @@ final class FrameInterpolator {
         isActive
             && CVPixelBufferGetWidth(pixelBuffer) == width
             && CVPixelBufferGetHeight(pixelBuffer) == height
-            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
     }
 
     @discardableResult
@@ -177,7 +183,7 @@ final class FrameInterpolator {
     private func canAcceptLocked(_ pixelBuffer: CVPixelBuffer) -> Bool {
         CVPixelBufferGetWidth(pixelBuffer) == width
             && CVPixelBufferGetHeight(pixelBuffer) == height
-            && CVPixelBufferGetPixelFormatType(pixelBuffer) == format
+            && FrameGenerationSource.isSupported(UInt32(CVPixelBufferGetPixelFormatType(pixelBuffer)))
     }
 
     private func process(_ pixelBuffer: CVPixelBuffer, pts: CMTime,
@@ -202,7 +208,38 @@ final class FrameInterpolator {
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
@@ -213,16 +250,9 @@ final class FrameInterpolator {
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
@@ -241,7 +271,7 @@ final class FrameInterpolator {
                 interpolationPhase: [0.5],
                 destinationFrames: [destinationFrame]),
               let processor = currentProcessor() else {
-            onRealOnly?(sourceForCompare, pts, receivedAt)
+            onRealOnly?(pixelBuffer, pts, receivedAt)
             finish(generation: generation)
             return
         }
@@ -253,21 +283,33 @@ final class FrameInterpolator {
             self.lock.lock()
             self.lastLatencyMs = ms
             let stillCurrent = self.active && generation == self.generation
+            let staticBypassCount = self.staticBypass
+            self.staticBypass = 0
             self.lock.unlock()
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
+                    print(String(format: "fi: interpolated %.2f ms (sad %.3f, attachments %@, staticBypass %d)",
+                                 ms, sad, attachmentsValid ? "ok" : "mismatch", staticBypassCount))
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
@@ -345,12 +387,16 @@ final class FrameInterpolator {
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
@@ -362,11 +408,42 @@ final class FrameInterpolator {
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
+            let ok = FrameGenerationSource.downshiftP010Plane(
+                src: src, srcStride: CVPixelBufferGetBytesPerRowOfPlane(source, plane),
+                dst: dst, dstStride: CVPixelBufferGetBytesPerRowOfPlane(destination, plane),
+                width: samplesPerRow, height: rows)
+            guard ok else { return false }
+        }
+        return true
+    }
+
     private func copy420(_ source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
         guard CVPixelBufferGetPixelFormatType(source) == format,
               CVPixelBufferGetPixelFormatType(destination) == format else { return false }
@@ -391,19 +468,32 @@ final class FrameInterpolator {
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
diff --git a/Sources/FramePlanning/FrameGenerationSource.swift b/Sources/FramePlanning/FrameGenerationSource.swift
new file mode 100644
--- /dev/null
+++ b/Sources/FramePlanning/FrameGenerationSource.swift
@@ -0,0 +1,77 @@
+import Foundation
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
+}
diff --git a/Tests/FramePlanningTests/FrameGenerationSourceTests.swift b/Tests/FramePlanningTests/FrameGenerationSourceTests.swift
new file mode 100644
--- /dev/null
+++ b/Tests/FramePlanningTests/FrameGenerationSourceTests.swift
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
+}
```

## 6. Review boundary

This diff contains the current uncommitted HDR frame-generation work, including the earlier green-screen and static-flicker fixes that had not been committed. The newest changes are limited to:

- bypass state update inside `shouldInterpolate == false`,
- `staticBypass` counter placement,
- SIMD16 P010 conversion with no LUT/scratch,
- tests for all 10-bit codes and interleaved chroma row geometry.

No SDR Clear rendering code from `d25cda2` and no frame-generation scheduling logic from `e335162` was changed in this turn.

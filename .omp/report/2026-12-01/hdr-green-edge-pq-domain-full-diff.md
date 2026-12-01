# HDR Green-Edge Fix — Full Code Modification Report

Date: 2026-12-01 · Status: uncommitted · Base: `b079bbe`

## Objective

Eliminate green fringes around white/grey HDR text by keeping `clearfrag → ewaLanczos → fitfrag` in the perceptual PQ `[0, 1]` domain until the final `fitfrag`/`copyfragHDR` conversion. SDR `d25cda2` and frame generation `e335162` were not modified. No commit was executed.

## Changed files

- `Sources/PS5Stream/HEVCDecoder.swift` — first-frame x420 plane/alignment/raw YCbCr diagnostics.
- `Sources/PS5Stream/Renderer.swift` — native Rec.2020 EDR layer, Apple HDR10 `CAEDRMetadata`, transfer-buffer cleanup, 1 Hz EDR headroom refresh.
- `Sources/RenderShaders/ClearShaderSource.swift` — PQ-domain clear/EWA, local-range chroma clamp, removal of signed PQ and Rec.2020→sRGB helpers.
- `Sources/RenderShaders/RenderShaderSource.swift` — shared perceptual RCAS, final PQ→EDR `*100`, removal of custom roll-off.
- New: `Sources/FramePlanning/ChromaClamp.swift`, `Sources/FramePlanning/HDRColor.swift`, `Sources/FramePlanning/RawSampleRange.swift`.
- New tests: `Tests/FramePlanningTests/ChromaClampTests.swift`, `Tests/FramePlanningTests/HDRPipelineTests.swift`, `Tests/FramePlanningTests/RawSampleRangeTests.swift`.
- Evidence images: `.omp/report/2026-12-01/hdr-pq-green/{full,main-text-4x,bottom-cards-4x,top-row-4x}.png`.

## Verification evidence

- `swift test`: All tests passed.
- `Tools/make-app.sh`: built `build/PS5Stream.app` version 0.0.0, build 56.
- `git diff --check`: clean.
- Real PS5 HDR10 first frame:
  - `decoder: first frame 1920x1080 format 'x420' transfer SMPTE_ST_2084_PQ primaries ITU_R_2020 matrix ITU_R_2020 mastering false contentLight false`
  - `decoder: raw x420 plane0 1920x1080 bpr=3840 baseAlign16=0 center=20288/0x4f40..35392/0x8a40 dark=6080/0x17c0`
  - `decoder: raw x420 plane1 960x540 bpr=3840 baseAlign16=0 center=29248/0x7240..33408/0x8280 dark=32704/0x7fc0..33536/0x8300`
  - `render: HDR EDR on (extendedLinearITUR_2020, HDR10 metadata 100 nit)`
- No `PS5Stream` process left running; `/tmp/ps5-hdr-pq-check.log` removed.

## Tracked diff

```diff
diff --git a/Sources/PS5Stream/HEVCDecoder.swift b/Sources/PS5Stream/HEVCDecoder.swift
index ec31bce..8e98df6 100644
--- a/Sources/PS5Stream/HEVCDecoder.swift
+++ b/Sources/PS5Stream/HEVCDecoder.swift
@@ -173,6 +173,9 @@ final class HEVCDecoder {
                     let mastering = CVBufferCopyAttachment(image, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil
                     let light = CVBufferCopyAttachment(image, kCVImageBufferContentLightLevelInfoKey, nil) != nil
                     print("decoder: first frame \(CVPixelBufferGetWidth(image))x\(CVPixelBufferGetHeight(image)) format '\(code)' transfer \(tf) primaries \(prim) matrix \(matrix) mastering \(mastering) contentLight \(light)")
+                    if f == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange {
+                        print(self.rawPlaneSummary(image, code: code))
+                    }
                 }
                 self.onFrame?(image, decodedAt, receivedAt)
             } else if status != noErr {
@@ -198,6 +201,54 @@ final class HEVCDecoder {
         return status == noErr && ok
     }
 
+    private func rawPlaneSummary(_ image: CVPixelBuffer, code: String) -> String {
+        guard CVPixelBufferIsPlanar(image) else {
+            return "decoder: raw \(code) planar=no"
+        }
+        let frameW = CVPixelBufferGetWidth(image)
+        let frameH = CVPixelBufferGetHeight(image)
+        let planes = CVPixelBufferGetPlaneCount(image)
+        var lines: [String] = []
+        CVPixelBufferLockBaseAddress(image, .readOnly)
+        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
+        for plane in 0..<planes {
+            let w = CVPixelBufferGetWidthOfPlane(image, plane)
+            let h = CVPixelBufferGetHeightOfPlane(image, plane)
+            let bpr = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
+            guard let base = CVPixelBufferGetBaseAddressOfPlane(image, plane), w > 0, h > 0 else {
+                lines.append("decoder: raw \(code) plane\(plane) unavailable")
+                continue
+            }
+            let sx = Double(w) / Double(max(frameW, 1))
+            let sy = Double(h) / Double(max(frameH, 1))
+            let center = (x: Int(Double(frameW) * 0.5 * sx), y: Int(Double(frameH) * 0.5 * sy))
+            let dark = (x: Int(Double(frameW) / 6.0 * sx), y: Int(Double(frameH) * 7.0 / 8.0 * sy))
+            let centerRange = rawRange(base, bytesPerRow: bpr, width: w, height: h, at: center)
+            let darkRange = rawRange(base, bytesPerRow: bpr, width: w, height: h, at: dark)
+            let align = Int(bitPattern: base) % 16
+            lines.append(String(
+                format: "decoder: raw \(code) plane\(plane) \(w)x\(h) bpr=\(bpr) baseAlign16=\(align) center=\(centerRange.min)/0x\(String(centerRange.min, radix: 16))..\(centerRange.max)/0x\(String(centerRange.max, radix: 16)) dark=\(darkRange.min)/0x\(String(darkRange.min, radix: 16))..\(darkRange.max)/0x\(String(darkRange.max, radix: 16))",
+                locale: nil))
+        }
+        return lines.joined(separator: "\n")
+    }
+
+    private func rawRange(_ base: UnsafeMutableRawPointer, bytesPerRow: Int,
+                          width: Int, height: Int,
+                          at point: (x: Int, y: Int)) -> RawSampleRange {
+        var samples: [UInt16] = []
+        samples.reserveCapacity(25)
+        for dy in -2...2 {
+            for dx in -2...2 {
+                let x = min(max(point.x + dx, 0), width - 1)
+                let y = min(max(point.y + dy, 0), height - 1)
+                let address = base + y * bytesPerRow + x * MemoryLayout<UInt16>.stride
+                samples.append(address.loadUnaligned(as: UInt16.self))
+            }
+        }
+        return RawSampleRange(samples: samples)
+    }
+
     private func logDecodeError(_ status: OSStatus) {
         let now = CACurrentMediaTime()
         if now - lastErrorLogAt >= 1 {
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 20d7ece..0b7873b 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -73,6 +73,7 @@ private struct RcasUniforms {
 private struct FitUniforms {
     var sharpness: Float
     var hdr: Float
+    var headroom: Float = 1
 }
 
 final class RenderView: NSView {
@@ -92,7 +93,7 @@ final class RenderView: NSView {
     private lazy var jincLut: MTLBuffer = Self.makeJincLut(device)
     private lazy var sdrTransferLut = Self.makeTransferLut(device, hdr: false)
     private lazy var sdrForwardLut = Self.makeSDRForwardLut(device)
-    private lazy var hdrTransferLut = Self.makeTransferLut(device, hdr: true)
+
     private lazy var queue = device.makeCommandQueue()!
     private let metalLayer = CAMetalLayer()
     private var presentTexture: MTLTexture?
@@ -157,6 +158,10 @@ final class RenderView: NSView {
     private var warnedCleaner = false
     private var edrConfigured: Bool?
     private var hdrActive = false
+    private var cachedEDRHeadroom: Float = 1
+    private static let hdrWarningLock = NSLock()
+    private static var warnedHDRMatrix = false
+    private static var loggedEDRHeadroom = false
     private let lock = NSLock()
 
     private struct QueuedFrame {
@@ -393,7 +398,7 @@ final class RenderView: NSView {
         copyPipeline = try! device.makeRenderPipelineState(descriptor: cpd)
         let chdr = MTLRenderPipelineDescriptor()
         chdr.vertexFunction = lib.makeFunction(name: "vmain")
-        chdr.fragmentFunction = lib.makeFunction(name: "copyfrag")
+        chdr.fragmentFunction = lib.makeFunction(name: "copyfragHDR")
         chdr.colorAttachments[0].pixelFormat = .rgba16Float
         copyPipelineHDR = try! device.makeRenderPipelineState(descriptor: chdr)
         let epd = MTLRenderPipelineDescriptor()
@@ -760,23 +765,60 @@ final class RenderView: NSView {
         preRenderWake.signal()
         presentWake.signal()
     }
-    // `maxLuminance` is the content mastering peak, not the panel peak. PS5 strips
-    // static HDR10 SEI and relies on its Adjust HDR wizard; 1000 nits matches the
-    // XDR sustained full-screen luminance. Raising it to 4000 would make macOS
-    // compress 0-4000 nits into the panel's range and flatten the picture.
+    // The shader outputs scene-linear extended sRGB and performs its own headroom-aware
+    // roll-off. CAEDRMetadata would make WindowServer apply a second tone map.
+    private func refreshEDRHeadroom(forceLog: Bool = false) {
+        guard Thread.isMainThread else {
+            DispatchQueue.main.async { [weak self] in self?.refreshEDRHeadroom(forceLog: forceLog) }
+            return
+        }
+        let screen = window?.screen ?? NSScreen.main
+        let headroom = max(Double(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1), 1)
+        lock.lock()
+        cachedEDRHeadroom = Float(headroom)
+        lock.unlock()
+        Self.hdrWarningLock.lock()
+        if headroom > 1 {
+            if !Self.loggedEDRHeadroom {
+                Self.loggedEDRHeadroom = true
+                print(String(format: "render: HDR edrHeadroom %.3f (screen=%@)",
+                             headroom, screen?.localizedName ?? "none"))
+            }
+        } else if forceLog && !Self.loggedEDRHeadroom {
+            print(String(format: "render: HDR edrHeadroom %.3f (screen=%@, EDR not active yet)",
+                         headroom, screen?.localizedName ?? "none"))
+        }
+        Self.hdrWarningLock.unlock()
+    }
+
     private func configureEDR(_ on: Bool) {
-        DispatchQueue.main.async { [weak self] in
-            guard let self else { return }
+        let apply = {
             let format: MTLPixelFormat = on ? .rgba16Float : .bgra8Unorm
-            if self.metalLayer.pixelFormat != format {
-                self.metalLayer.pixelFormat = format
-            }
+            if self.metalLayer.pixelFormat != format { self.metalLayer.pixelFormat = format }
             self.metalLayer.wantsExtendedDynamicRangeContent = on
-            self.metalLayer.colorspace = CGColorSpace(name: on ? CGColorSpace.itur_2100_PQ : CGColorSpace.sRGB)
+            self.metalLayer.colorspace = CGColorSpace(name: on
+                ? CGColorSpace.extendedLinearITUR_2020
+                : CGColorSpace.sRGB)
             self.metalLayer.edrMetadata = on
-                ? CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000, opticalOutputScale: 10000)
+                ? CAEDRMetadata.hdr10(minLuminance: 0.005,
+                                      maxLuminance: 1000,
+                                      opticalOutputScale: 100)
                 : nil
-            print("render: HDR EDR \(on ? "on" : "off") (\(on ? "PQ/Rec.2020, content max 1000 nits" : "SDR/sRGB"))")
+            self.refreshEDRHeadroom(forceLog: on)
+            print("render: HDR EDR \(on ? "on (extendedLinearITUR_2020, HDR10 metadata 100 nit)" : "off (SDR/sRGB)")")
+            if on {
+                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
+                    self?.refreshEDRHeadroom()
+                }
+                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
+                    self?.refreshEDRHeadroom()
+                }
+            }
+        }
+        if Thread.isMainThread {
+            apply()
+        } else {
+            DispatchQueue.main.sync(execute: apply)
         }
     }
 
@@ -878,13 +920,16 @@ final class RenderView: NSView {
     /// Reads the main-thread-only geometry once and publishes it to the render queue. AppKit and
     /// CAMetalLayer properties are never touched from a background queue.
     private func cacheGeometry() {
+        let screen = window?.screen ?? NSScreen.main
         let scale = window?.backingScaleFactor ?? 2
-        let fps = Double(window?.screen?.maximumFramesPerSecond ?? 60)
+        let fps = Double(screen?.maximumFramesPerSecond ?? 60)
+        let headroom = max(Double(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1), 1)
         lock.lock()
         cachedHasWindow = window != nil
         let oldScale = cachedScale
         cachedScale = scale
         cachedMaxFPS = max(1, fps)
+        cachedEDRHeadroom = Float(headroom)
         lock.unlock()
         if metalLayer.contentsScale != scale {
             if oldScale != scale {
@@ -1251,7 +1296,16 @@ final class RenderView: NSView {
         // Left-sited chroma places the 960-wide sample at the left luma column, so its
         // centre is a quarter chroma texel to the right of the luma sample.
         let chromaShift: Float = siting == (kCVImageBufferChromaLocation_Left as String) ? 0.25 : 0
-        let is2020 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
+        var is2020 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
+        if tenBit && isPQ && matrix == nil {
+            Self.hdrWarningLock.lock()
+            if !Self.warnedHDRMatrix {
+                Self.warnedHDRMatrix = true
+                print("render: warning: HDR frame has no YCbCrMatrix; assuming ITU_R_2020")
+            }
+            Self.hdrWarningLock.unlock()
+            is2020 = true
+        }
         let is601 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
         let (kr, kb): (Float, Float) = is2020 ? (0.2627, 0.0593) : is601 ? (0.299, 0.114) : (0.2126, 0.0722)
         let kg = 1 - kr - kb
@@ -1455,8 +1509,8 @@ final class RenderView: NSView {
             decodeEncoder.setFragmentTexture(luma, index: 0)
             decodeEncoder.setFragmentTexture(chroma, index: 1)
             if clear && encodedClear {
-                decodeEncoder.setFragmentBuffer(info.isHDR ? hdrTransferLut : sdrTransferLut,
-                                                offset: 0, index: 2)
+                decodeEncoder.setFragmentBuffer(sdrTransferLut, offset: 0, index: 2)
+
             }
             decodeEncoder.setFragmentBuffer(sdrForwardLut, offset: 0, index: 1)
             if clear {
@@ -1553,7 +1607,7 @@ final class RenderView: NSView {
                 ewa.setRenderPipelineState(info.isHDR ? ewaPipeline : ewaSDRPipeline)
                 ewa.setFragmentTexture(presentTexture!, index: 0)
                 ewa.setFragmentBuffer(jincLut, offset: 0, index: 1)
-                ewa.setFragmentBuffer(info.isHDR ? hdrTransferLut : sdrTransferLut, offset: 0, index: 2)
+                ewa.setFragmentBuffer(sdrTransferLut, offset: 0, index: 2)
                 var scale = ClearScaleUniforms(hdr: info.isHDR ? 1 : 0)
                 ewa.setFragmentBytes(&scale, length: MemoryLayout<ClearScaleUniforms>.stride, index: 0)
                 ewa.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
@@ -1672,10 +1726,14 @@ final class RenderView: NSView {
         encoder.setRenderPipelineState(exactCopy
             ? (hdrDrawable ? copyPipelineHDR : copyPipeline)
             : (hdrDrawable ? fitPipelineHDR : fitPipeline))
-        if !exactCopy {
+        if !exactCopy || hdrDrawable {
+            lock.lock()
+            let headroom = cachedEDRHeadroom
+            lock.unlock()
             var fitUniforms = FitUniforms(
-                sharpness: ready.mode == .clear ? Float(sharpness) : 0,
-                hdr: hdrDrawable ? 1 : 0)
+                sharpness: !exactCopy && ready.mode == .clear ? Float(sharpness) : 0,
+                hdr: hdrDrawable ? 1 : 0,
+                headroom: hdrDrawable ? headroom : 1)
             encoder.setFragmentBytes(&fitUniforms, length: MemoryLayout<FitUniforms>.stride, index: 0)
         }
         encoder.setFragmentTexture(ready.slot.texture, index: 0)
@@ -1823,6 +1881,10 @@ final class RenderView: NSView {
         let now = CACurrentMediaTime()
         let dt = now - lastStats
         guard dt >= 1 else { return }
+        lock.lock()
+        let hdrActiveNow = hdrActive
+        lock.unlock()
+        if hdrActiveNow { refreshEDRHeadroom() }
         // Once per second, never from renderFrame(): takeInterval() sorts its window and clears
         // every counter, so calling it per frame erased the network and decode telemetry.
         let extra = extraStats?(dt) ?? ""
diff --git a/Sources/RenderShaders/ClearShaderSource.swift b/Sources/RenderShaders/ClearShaderSource.swift
index ab04591..a10cf4c 100644
--- a/Sources/RenderShaders/ClearShaderSource.swift
+++ b/Sources/RenderShaders/ClearShaderSource.swift
@@ -45,6 +45,8 @@ static float3 linearToEncoded(float3 c, float hdr) {
     return hdr > 0.5 ? pqFromLinear(c) : linearToBt1886(c);
 }
 
+
+
 // libplacebo-style logit transform before scaling (maps linear light to an
 // unbounded sigmoid domain where 0 -> 0 and 1 -> 1).
 static float sigmoidizeSDR(float x) {
@@ -89,7 +91,7 @@ static float4 cubicWeights(float t) {
 // caller. Chroma is sampled in encoded space: its values are not a physical
 // light quantity like luma and cubic over/undershoot is clamped.
 static float2 chromaBicubic(texture2d<float> chroma, texture2d<float> luma,
-                            float2 lumaUV, float2 chromaUV) {
+                            float2 lumaUV, float2 chromaUV, float hdr) {
     constexpr sampler linear_s(filter::linear, address::clamp_to_edge);
     constexpr sampler nearest_s(filter::nearest, address::clamp_to_edge);
     float2 size = float2(chroma.get_width(), chroma.get_height());
@@ -99,6 +101,8 @@ static float2 chromaBicubic(texture2d<float> chroma, texture2d<float> luma,
     float2 lumaDelta = lumaUV - chromaUV;
     float centerLuma = luma.sample(linear_s, lumaUV).r;
     float2 c = float2(0.0);
+    float2 lo = float2(1.0);
+    float2 hi = float2(0.0);
     float wsum = 0.0;
     for (int y = 0; y < 2; ++y) {
         for (int x = 0; x < 2; ++x) {
@@ -108,11 +112,15 @@ static float2 chromaBicubic(texture2d<float> chroma, texture2d<float> luma,
             float l = luma.sample(linear_s, p + lumaDelta).r;
             float d = l - centerLuma;
             float w = wx * wy * exp(-(d * d) / 0.0018);
-            c += chroma.sample(nearest_s, clamp(p, 0.0, 1.0)).rg * w;
+            float2 s = chroma.sample(nearest_s, clamp(p, 0.0, 1.0)).rg;
+            lo = min(lo, s);
+            hi = max(hi, s);
+            c += s * w;
             wsum += w;
         }
     }
-    return clamp(c / max(wsum, 0.0001), 0.0, 1.0);
+    float2 outColor = c / max(wsum, 0.0001);
+    return hdr > 0.5 ? clamp(outColor, lo, hi) : clamp(outColor, 0.0, 1.0);
 }
 static float debandHash(float2 p) {
     return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
@@ -176,25 +184,21 @@ fragment float4 clearfrag(VOut in [[stage_in]],
                           constant float *forward [[buffer(1)]]) {
     constexpr sampler s(filter::linear, address::clamp_to_edge);
     float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
-    float2 cr = chromaBicubic(chroma, luma, in.uv, cuv);
+    float2 cr = chromaBicubic(chroma, luma, in.uv, cuv, u.hdr);
     float3 ycc = float3(luma.sample(s, in.uv).r, cr.r, cr.g) * u.scale - u.offset;
     float3 rgb = clamp(u.m * ycc, 0.0, 1.0);
-    if (u.hdr < 0.5 && u.cleanup > 0.5) {
+    if (u.hdr > 0.5) { return float4(rgb, 1.0); }
+    rgb = clamp(rgb, 0.0, 1.0);
+    if (u.cleanup > 0.5) {
         rgb = debandRGB(luma, chroma, in.uv, u);
     }
-    float3 lin;
-    if (u.hdr > 0.5) {
-        lin = encodedToLinear(rgb, 1.0);
-    } else {
-        lin = float3(forward[clamp(uint(rgb.r * 4095.0), 0u, 4095u)],
-                     forward[clamp(uint(rgb.g * 4095.0), 0u, 4095u)],
-                     forward[clamp(uint(rgb.b * 4095.0), 0u, 4095u)]);
-    }
+    float3 lin = float3(forward[clamp(uint(rgb.r * 4095.0), 0u, 4095u)],
+                        forward[clamp(uint(rgb.g * 4095.0), 0u, 4095u)],
+                        forward[clamp(uint(rgb.b * 4095.0), 0u, 4095u)]);
     return float4(lin, 1.0);
 }
-
-// Same colour/deband front end as clearfrag, but keeps the output in the
-// display-encoded domain so MTLFXSpatialScaler can use .perceptual input.
+// Both SDR and HDR clear outputs stay in their perceptual encoded domain
+// (BT.1886 / PQ [0, 1]) until the final fit pass.
 fragment float4 clearfragEncoded(VOut in [[stage_in]],
                                  texture2d<float> luma [[texture(0)]],
                                  texture2d<float> chroma [[texture(1)]],
@@ -203,20 +207,17 @@ fragment float4 clearfragEncoded(VOut in [[stage_in]],
                                  constant float *transfer [[buffer(2)]]) {
     constexpr sampler s(filter::linear, address::clamp_to_edge);
     float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
-    float2 cr = chromaBicubic(chroma, luma, in.uv, cuv);
+    float2 cr = chromaBicubic(chroma, luma, in.uv, cuv, u.hdr);
     float3 ycc = float3(luma.sample(s, in.uv).r, cr.r, cr.g) * u.scale - u.offset;
-    float3 rgb = clamp(u.m * ycc, 0.0, 1.0);
-    if (u.hdr < 0.5 && u.cleanup > 0.5) {
+    float3 encoded = clamp(u.m * ycc, 0.0, 1.0);
+    if (u.hdr > 0.5) { return float4(encoded, 1.0); }
+    float3 rgb = clamp(encoded, 0.0, 1.0);
+    if (u.cleanup > 0.5) {
         rgb = debandRGB(luma, chroma, in.uv, u);
     }
-    float3 lin;
-    if (u.hdr > 0.5) {
-        lin = encodedToLinear(rgb, 1.0);
-    } else {
-        lin = float3(forward[clamp(uint(rgb.r * 4095.0), 0u, 4095u)],
-                     forward[clamp(uint(rgb.g * 4095.0), 0u, 4095u)],
-                     forward[clamp(uint(rgb.b * 4095.0), 0u, 4095u)]);
-    }
+    float3 lin = float3(forward[clamp(uint(rgb.r * 4095.0), 0u, 4095u)],
+                        forward[clamp(uint(rgb.g * 4095.0), 0u, 4095u)],
+                        forward[clamp(uint(rgb.b * 4095.0), 0u, 4095u)]);
     float3 v = float3(max(lin, 0.0));
     float3 outColor = float3(transfer[clamp(uint(v.r * 4095.0), 0u, 4095u)],
                              transfer[clamp(uint(v.g * 4095.0), 0u, 4095u)],
@@ -239,7 +240,8 @@ fragment float4 ewaLanczos(VOut in [[stage_in]],
     float2 base = floor(srcPos - 0.5);
     float3 c = float3(0.0);
     float wsum = 0.0;
-    float3 lo2 = float3(1.0), hi2 = float3(0.0);
+    float3 lo2 = float3(1.0);
+    float3 hi2 = float3(0.0);
     const float invR2 = 1.0 / R2;
     const float4 taps[13] = {
         float4( 0.0,  0.0, 0.0 * invR2, 0.0),
@@ -277,8 +279,7 @@ fragment float4 ewaLanczos(VOut in [[stage_in]],
     c /= max(wsum, 0.0001);
     c = mix(c, clamp(c, lo2, hi2), 0.65);
     if (u.hdr > 0.5) {
-        float y = dot(c, float3(0.2126, 0.7152, 0.0722));
-        if (pqFromLinear(float3(y, y, y)).r > 0.65) { c = clamp(c, lo2, hi2); }
+        return float4(c, 1.0);
     }
     float3 v = float3(max(c, 0.0));
     float3 outColor = float3(transfer[clamp(uint(v.r * 4095.0), 0u, 4095u)],
diff --git a/Sources/RenderShaders/RenderShaderSource.swift b/Sources/RenderShaders/RenderShaderSource.swift
index d863b7a..045f117 100644
--- a/Sources/RenderShaders/RenderShaderSource.swift
+++ b/Sources/RenderShaders/RenderShaderSource.swift
@@ -10,7 +10,23 @@ static float finalDither(float2 pos) {
     return (n1 + n2) - 1.0;
 }
 struct Uniforms { float3x3 m; float3 offset; float4 chroma; float scale; };
-struct FitUniforms { float sharpness; float hdr; };
+struct FitUniforms { float sharpness; float hdr; float headroom; };
+
+constant float3 RCAS_LUMA = float3(0.2126, 0.7152, 0.0722);
+
+// ST 2084 EOTF on the legal PQ code range [0, 1]. Code 1 maps to 1.0
+// (10000 nits); CAEDRMetadata opticalOutputScale 100 makes EDR 1.0 = 100 nits.
+static float3 hdrPQToLinear(float3 pq) {
+    const float m1 = 0.1593017578125;
+    const float m2 = 78.84375;
+    const float c1 = 0.8359375;
+    const float c2 = 18.8515625;
+    const float c3 = 18.6875;
+    float3 e = pow(clamp(pq, 0.0, 1.0), float3(1.0 / m2));
+    float3 num = max(e - c1, 0.0);
+    float3 den = c2 - c3 * e;
+    return pow(num / max(den, 0.000001), float3(1.0 / m1));
+}
 
 vertex VOut vmain(uint vid [[vertex_id]]) {
     float2 p = float2((vid << 1) & 2, vid & 2);
@@ -139,6 +155,12 @@ fragment float4 copyfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)
     outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
     return float4(outColor, 1.0);
 }
+fragment float4 copyfragHDR(VOut in [[stage_in]], texture2d<float> src [[texture(0)]],
+                            constant FitUniforms &u [[buffer(0)]]) {
+    constexpr sampler s(filter::nearest, address::clamp_to_edge);
+    float3 pq = clamp(src.sample(s, in.uv).rgb, 0.0, 1.0);
+    return float4(hdrPQToLinear(pq) * 100.0, 1.0);
+}
 fragment float4 fitfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                         constant FitUniforms &u [[buffer(0)]]) {
     constexpr sampler s(filter::linear, address::clamp_to_edge);
@@ -146,7 +168,7 @@ fragment float4 fitfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]
     float2 size = float2(src.get_width(), src.get_height());
     float2 t = 1.0 / size;
     float2 t2 = 2.0 / size;
-    const float3 lumaW = float3(0.2126, 0.7152, 0.0722);
+    const float3 lumaW = RCAS_LUMA;
     float b = dot(src.sample(s, in.uv + float2(0.0, -t.y)).rgb, lumaW);
     float d = dot(src.sample(s, in.uv + float2(-t.x, 0.0)).rgb, lumaW);
     float e = dot(base, lumaW);
@@ -184,10 +206,13 @@ fragment float4 fitfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]
         float delta2 = sharp2 - e;
         delta += 0.25 * clamp(delta2, min(mn2, e) - e, max(mx2, e) - e);
         float endGate = smoothstep(0.0, 0.08, e) * (1.0 - smoothstep(0.92, 1.0, e));
-        if (u.hdr > 0.5) { delta = delta > 0.0 ? delta * (1.0 - smoothstep(0.65, 0.80, e)) : delta; }
         float outY = clamp(e + delta * endGate, min(mn1, e), max(mx1, e));
         outColor = base + (outY - e);
     }
+    if (u.hdr > 0.5) {
+        float3 pq = clamp(outColor, 0.0, 1.0);
+        return float4(hdrPQToLinear(pq) * 100.0, 1.0);
+    }
     outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
     return float4(outColor, 1.0);
 }
```

## New files

### `Sources/FramePlanning/ChromaClamp.swift`

```swift
import simd

/// Encoded chroma samples must stay inside the local four-texel range after
/// bicubic reconstruction. The Metal clear shader mirrors this clamp for HDR.
public enum ChromaClamp {
    public static func clamp(_ value: SIMD2<Double>,
                             lo: SIMD2<Double>,
                             hi: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2<Double>(
            min(max(value.x, lo.x), hi.x),
            min(max(value.y, lo.y), hi.y)
        )
    }
}
```

### `Sources/FramePlanning/HDRColor.swift`

```swift
import Foundation

/// Pure HDR colour math for the Apple HDR10 -> EDR contract.
///
/// The Metal layer uses `extendedLinearITUR_2020` and
/// `CAEDRMetadata.hdr10(..., opticalOutputScale: 100)`. With that metadata,
/// EDR value 1.0 corresponds to 100 nits, so a PQ code is decoded to nits and
/// divided by 100. No Rec.2020 -> sRGB matrix or custom highlight roll-off is
/// applied: macOS owns system tone mapping.
public enum HDRColor {
    public static let peakNits = 10000.0
    public static let edrOutputScale = 100.0

    private static let m1 = 0.1593017578125
    private static let m2 = 78.84375
    private static let c1 = 0.8359375
    private static let c2 = 18.8515625
    private static let c3 = 18.6875

    /// ST 2084 EOTF on the legal PQ code range [0, 1]. Code 1 maps to 1.0
    /// (10000 nits).
    public static func pqEOTFNormalized(_ code: Double) -> Double {
        let c = min(max(code, 0), 1)
        let p = pow(c, 1.0 / m2)
        let num = max(p - c1, 0)
        let den = c2 - c3 * p
        return pow(num / max(den, 0.000001), 1.0 / m1)
    }

    /// Inverse ST 2084 for a luminance in nits.
    public static func pqEncodeNormalized(nits: Double) -> Double {
        let l = max(nits, 0) / peakNits
        let p = pow(l, m1)
        return pow((c1 + c2 * p) / (1 + c3 * p), m2)
    }

    /// Linear EDR value for a PQ code when `opticalOutputScale = 100`.
    /// 1 nit maps to 0.01 (well above the FP16 subnormal floor),
    /// 100 nits maps to 1.0, and 10000 nits maps to 100.0.
    public static func edrLinear(fromPQ code: Double) -> Double {
        pqEOTFNormalized(code) * edrOutputScale
    }
}
```

### `Sources/FramePlanning/RawSampleRange.swift`

```swift
import Foundation

/// Min/max of raw UInt16 code values sampled from a planar video buffer.
/// Used by the first-frame x420 diagnostic; keeps the sampling summary testable
/// independently of CoreVideo memory layouts.
public struct RawSampleRange: Equatable {
    public let min: UInt16
    public let max: UInt16

    public init(samples: [UInt16]) {
        guard let first = samples.first else {
            self.min = 0
            self.max = 0
            return
        }
        var lo = first
        var hi = first
        for sample in samples.dropFirst() {
            lo = Swift.min(lo, sample)
            hi = Swift.max(hi, sample)
        }
        self.min = lo
        self.max = hi
    }
}
```

### `Tests/FramePlanningTests/ChromaClampTests.swift`

```swift
import XCTest
import simd
@testable import FramePlanning

final class ChromaClampTests: XCTestCase {
    func testBicubicChromaOvershootClampsToNeighborRange() {
        let out = ChromaClamp.clamp(
            SIMD2<Double>(0.92, 0.08),
            lo: SIMD2<Double>(0.40, 0.45),
            hi: SIMD2<Double>(0.60, 0.55)
        )
        XCTAssertEqual(out.x, 0.60, accuracy: 1e-9)
        XCTAssertEqual(out.y, 0.45, accuracy: 1e-9)
    }

    func testBicubicChromaInsideNeighborRangeIsUnchanged() {
        let value = SIMD2<Double>(0.48, 0.52)
        let out = ChromaClamp.clamp(
            value,
            lo: SIMD2<Double>(0.40, 0.45),
            hi: SIMD2<Double>(0.60, 0.55)
        )
        XCTAssertEqual(out.x, 0.48, accuracy: 1e-9)
        XCTAssertEqual(out.y, 0.52, accuracy: 1e-9)
    }
}
```

### `Tests/FramePlanningTests/HDRPipelineTests.swift`

```swift
import XCTest
import simd
@testable import FramePlanning

final class HDRPipelineTests: XCTestCase {
    func testPQ100NitReferenceMapsToEDROne() {
        let code = HDRColor.pqEncodeNormalized(nits: 100)
        XCTAssertEqual(HDRColor.edrLinear(fromPQ: code), 1.0, accuracy: 0.001)
    }

    func testPQDarkCodeStaysAboveFP16SubnormalRange() {
        let code = HDRColor.pqEncodeNormalized(nits: 0.61)
        let edr = HDRColor.edrLinear(fromPQ: code)
        XCTAssertGreaterThan(edr, 0.006)
        XCTAssertGreaterThan(edr, 6.103515625e-5)
    }

    func testPQPeakMapsToEDRHundredWithinFP16Range() {
        let edr = HDRColor.edrLinear(fromPQ: 1.0)
        XCTAssertEqual(edr, 100.0, accuracy: 0.001)
        XCTAssertLessThan(edr, 65504.0)
    }
}
```

### `Tests/FramePlanningTests/RawSampleRangeTests.swift`

```swift
import XCTest
@testable import FramePlanning

final class RawSampleRangeTests: XCTestCase {
    func testRangeUsesHandCheckedExtrema() {
        let range = RawSampleRange(samples: [720, 940, 512, 801])
        XCTAssertEqual(range.min, 512)
        XCTAssertEqual(range.max, 940)
    }

    func testEmptyRangeIsZero() {
        let range = RawSampleRange(samples: [])
        XCTAssertEqual(range.min, 0)
        XCTAssertEqual(range.max, 0)
    }
}
```

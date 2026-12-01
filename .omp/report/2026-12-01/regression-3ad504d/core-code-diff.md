# 3ad504d 缺失核心代码 Diff 与归因纠偏补充

日期：2026-12-01 · 状态：仅补充工件，未修改代码、未回滚、未复测

本文件是新文件，**不改** `.omp/report/2026-12-01/regression-3ad504d/report.md`。用于补齐初报 Appendix D 因 9 份历史 Markdown 报告前置而被截断的核心代码 diff。

## 1. 归因纠偏（依据用户补充的实机表现，待 HUD 数据验证）

用户实机反馈已作为事实采信：

- SDR 与 HDR 操作延迟均大幅升高。
- `lowLatency` 开关与 `vsync` 切换均无改善。
- 父提交 `161be7e` 下 Clear 4K 延迟本身很低。
- HDR 一动就出问题。

由此纠偏：

1. 初报 §4.3 把高延迟归因于 HDR 专用 10↔8 bit 转换不成立：SDR 输入为 8-bit `420v`，不会进入 `downshiftTenBit420v` / `upshiftPerceptualProxyToP010`，但同样高延迟。必定存在同时作用于 SDR 与 HDR 的公共路径，或设置状态未生效。
2. HDR 运动异常仍与 `FrameGenerationSource.swift` / `FrameInterpolator.swift` 的新逻辑一致：
   - `blendedCode` / `upshiftPerceptualProxyLumaWithRawToP010` / `upshiftPerceptualProxyChromaToP010` 对运动帧混入未运动补偿的 `previousRaw` / `currentRaw` 均值，可能导致重影、撕裂、噪斑。
   - `smoothedChromaCode` 对交错 Cb/Cr plane 使用 `±1` 邻域，可能交叉污染色度分量。
   - 8-bit perceptual proxy 仍携带 PQ transfer attachment，可能与 VideoToolbox 运动估计语义冲突。
   - 上采样内层仍是逐像素标量循环，且 `submit` 的 `busy` 分支持锁做 source adaptation，可能阻塞并排队。
3. SDR/HDR 公共延迟优先怀疑被截断的 `Renderer.swift` 与设置链路：
   - 设置键迁移、`lowLatency` / `displaySyncEnabled` / `frameGeneration` 绑定是否失效。
   - `presentTexture` / pass / command buffer 是否引入额外同步或每帧分配。
   - `pending` / `ready` 队列在 `lowLatency` 下是否仍按节拍等待旧帧。

## 2. 补齐命令

```bash
git diff 161be7e..3ad504d -- \
  Sources/PS5Stream/Renderer.swift \
  Sources/PS5Stream/SettingsPanel.swift \
  Sources/FramePlanning/SettingsMigration.swift \
  Sources/FramePlanning/OutputResolution.swift \
  Sources/RenderShaders/
```

## 3. 完整输出（未截断）

````diff
diff --git a/Sources/FramePlanning/OutputResolution.swift b/Sources/FramePlanning/OutputResolution.swift
new file mode 100644
index 0000000..bbcd0fd
--- /dev/null
+++ b/Sources/FramePlanning/OutputResolution.swift
@@ -0,0 +1,47 @@
+import Foundation
+
+public enum OutputResolution: String, CaseIterable {
+    case native
+    case p1440
+    case p2160
+
+    public var size: (width: Int, height: Int) {
+        switch self {
+        case .native: return (1920, 1080)
+        case .p1440: return (2560, 1440)
+        case .p2160: return (3840, 2160)
+        }
+    }
+
+    public var label: String {
+        switch self {
+        case .native: return "Native"
+        case .p1440: return "1440p"
+        case .p2160: return "4K"
+        }
+    }
+}
+
+public enum SettingsDefaults {
+    public static let cleanup = true
+    public static let lowLatency = false
+    public static let frameGeneration = false
+    public static let outputResolution: OutputResolution = .p2160
+    public static let sharpness = 0.50
+    public static let hudEnabled = true
+    public static let hudOpacity = 0.35
+    public static let audioVolume: Float = 1.0
+    public static let vibration: Float = 0.2
+
+    public static let productKeys: [String] = [
+        "cleanup",
+        "lowLatency",
+        "frameGeneration",
+        "outputResolution",
+        "upscaleSharpness",
+        "hudEnabled",
+        "hudOpacity",
+        "audioVolume",
+        "vibration",
+    ]
+}
diff --git a/Sources/FramePlanning/SettingsMigration.swift b/Sources/FramePlanning/SettingsMigration.swift
new file mode 100644
index 0000000..ecd93c4
--- /dev/null
+++ b/Sources/FramePlanning/SettingsMigration.swift
@@ -0,0 +1,57 @@
+import Foundation
+
+public enum SettingsMigration {
+    public static func outputResolution(from values: [String: Any]) -> OutputResolution {
+        if values.keys.contains("outputResolution") {
+            guard let raw = values["outputResolution"] as? String,
+                  let stored = OutputResolution(rawValue: raw)
+            else { return SettingsDefaults.outputResolution }
+            return stored
+        }
+
+
+        let mode = values["upscalingMode"] as? String
+        let target = values["targetResolution"] as? String
+
+        switch mode {
+        case "off":
+            return .native
+        case "crisp":
+            return .p2160
+        case "clear":
+            return target == "p1440" ? .p1440 : .p2160
+        default:
+            return SettingsDefaults.outputResolution
+        }
+    }
+
+    public static func sharpness(from values: [String: Any]) -> Double {
+        if values.keys.contains("upscaleSharpness") {
+            guard let stored = finiteDouble(values["upscaleSharpness"])
+            else { return SettingsDefaults.sharpness }
+            return min(max(stored, 0), 1)
+        }
+
+        if let old = finiteDouble(values["rcasSharpness"]) {
+            return min(max(old, 0), 1)
+        }
+        return SettingsDefaults.sharpness
+    }
+
+    private static func finiteDouble(_ value: Any?) -> Double? {
+        guard let value else { return nil }
+        let candidate: Double?
+        switch value {
+        case let number as Double:
+            candidate = number
+        case let number as Int:
+            candidate = Double(number)
+        case let number as NSNumber:
+            candidate = number.doubleValue
+        default:
+            return nil
+        }
+        guard let candidate, candidate.isFinite else { return nil }
+        return candidate
+    }
+}
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 775ae16..7c851f8 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -1,9 +1,8 @@
 // Renders decoded 4:2:0 YCbCr (8-bit SDR or 10-bit HDR10) through artifact clean-up and colour
-// conversion, then scales it once: Catmull-Rom, or EASU + luma RCAS at 1440p/2160p. The layer
-// never rescales the finished image, so the window server does not add a second blur.
+// conversion, then either copies native 1080p unchanged or applies one fixed Clear Lanczos scale.
+// The layer never rescales a finished scaled frame, so the window server adds no second blur.
 //
-// Artifact clean-up (D or the settings panel) runs on the decoded planes before conversion: a
-// two-scale, edge-protected deband that hides the 8-bit stream's blocky gradients.
+// Artifact clean-up (D or the settings panel) is applied inside the Clear shader for SDR streams.
 
 import AppKit
 import CoreVideo
@@ -35,41 +34,7 @@ private struct ClearScaleUniforms {
     var hdr: Float
 }
 
-enum UpscalingMode: String {
-    case off
-    case crisp
-    case clear
-}
-enum TargetResolution: String {
-    case p1440
-    case p2160
-
-    var size: (width: Int, height: Int) {
-        switch self {
-        case .p1440: return (2560, 1440)
-        case .p2160: return (3840, 2160)
-        }
-    }
-
-    /// Standard raster target. Display adaptation happens only in presentReady, so the
-    /// upscaler always works on an exact 2560×1440 or 3840×2160 grid (2.0× from 1080p).
-    func outputSize(for drawable: (width: Int, height: Int)) -> (width: Int, height: Int) {
-        _ = drawable
-        return size
-    }
 
-    var label: String {
-        switch self {
-        case .p1440: return "1440p"
-        case .p2160: return "4K"
-        }
-    }
-}
-
-private struct RcasUniforms {
-    var sharpness: Float
-    var hdr: Float
-}
 private struct FitUniforms {
     var sharpness: Float
     var hdr: Float
@@ -88,7 +53,6 @@ final class RenderView: NSView {
         d.set(true, forKey: "stage2DebandV1")
         return true
     }()
-    private lazy var cleaner = ArtifactCleaner(device: device)
     private let device = MTLCreateSystemDefaultDevice()!
     private lazy var jincLut: MTLBuffer = Self.makeJincLut(device)
     private lazy var sdrTransferLut = Self.makeTransferLut(device, hdr: false)
@@ -98,36 +62,17 @@ final class RenderView: NSView {
     private let metalLayer = CAMetalLayer()
     private var presentTexture: MTLTexture?
     private var textureCache: CVMetalTextureCache!
-    private var pipeline: MTLRenderPipelineState!
-    private var presentPipeline: MTLRenderPipelineState!
     private var fitPipeline: MTLRenderPipelineState!
     private var fitPipelineHDR: MTLRenderPipelineState!
     private var clearPipeline: MTLRenderPipelineState!
-    private var clearPipelineEncoded: MTLRenderPipelineState!
-    private var spatialScaler: MTLFXSpatialScaler?
-    private var spatialKey = ""
-    private let clearSpatialEnabled = {
-        let value = (ProcessInfo.processInfo.environment["PS5STREAM_CLEAR_BACKEND"] ?? "ewa").lowercased()
-        return value == "metal" || value == "spatial"
-    }()
     private var ewaSDRPipeline: MTLRenderPipelineState!
     private var ewaPipeline: MTLRenderPipelineState!
-    private var lanczosVPipeline: MTLRenderPipelineState!
     private var copyPipeline: MTLRenderPipelineState!
     private var copyPipelineHDR: MTLRenderPipelineState!
-    private var easuPipeline: MTLRenderPipelineState!
-    private var rcasPipeline: MTLRenderPipelineState!
-    private var easuTexture: MTLTexture?
-    private var horizontalTexture: MTLTexture?
-    private var lanczosTexture: MTLTexture?
-    private(set) var upscalingMode: UpscalingMode = UpscalingMode(
-        rawValue: UserDefaults.standard.string(forKey: "upscalingMode") ?? "") ?? .clear
-    private(set) var targetResolution: TargetResolution = TargetResolution(
-        rawValue: UserDefaults.standard.string(forKey: "targetResolution") ?? "") ?? .p2160
-    private(set) var sharpness: Double = {
-        guard let n = UserDefaults.standard.object(forKey: "rcasSharpness") as? NSNumber else { return 0.50 }
-        return min(max(n.doubleValue, 0), 1)
-    }()
+    private var copyPipelineFloat: MTLRenderPipelineState!
+    private static let initialSettings = UserDefaults.standard.dictionaryRepresentation()
+    private(set) var outputResolution = SettingsMigration.outputResolution(from: initialSettings)
+    private(set) var sharpness = SettingsMigration.sharpness(from: initialSettings)
     private var settingsGeneration = 0
     private var displayLink: CADisplayLink?
     private var activity: NSObjectProtocol?
@@ -159,7 +104,6 @@ final class RenderView: NSView {
     private var cachedLayerContentsScale: Double = 2
     private var cachedLayerDrawableSize: (width: Int, height: Int) = (0, 0)
     private var warnedFormat = false
-    private var warnedCleaner = false
     private var edrConfigured: Bool?
     private var hdrActive = false
     private var cachedEDRHeadroom: Float = 1
@@ -167,6 +111,8 @@ final class RenderView: NSView {
     private var loggedFitParams = false
     private static let hdrWarningLock = NSLock()
     private static var warnedHDRMatrix = false
+    private static let chromaDebug = ChromaDebugConfig.fromEnvironment(ProcessInfo.processInfo.environment)
+    private static var loggedHDRSiting = false
     private static var loggedEDRHeadroom = false
     private let lock = NSLock()
 
@@ -174,6 +120,7 @@ final class RenderView: NSView {
         let buffer: CVPixelBuffer
         let decodeAt: CFTimeInterval
         let trace: FrameTrace
+        let isInterpolated: Bool
         var emittedAt: CFTimeInterval = 0
         var submittedAt: CFTimeInterval { decodeAt }
     }
@@ -182,7 +129,8 @@ final class RenderView: NSView {
         let slot: ReadyTexturePool.Slot
         let out: (width: Int, height: Int)
         let view: (x: Int, y: Int, width: Int, height: Int)
-        let mode: UpscalingMode
+        let resolution: OutputResolution
+        let isInterpolated: Bool
     }
     /// Decoded frames waiting for a screen refresh. Wi-Fi delivers frames in bursts, so keeping
     /// only the newest one threw away the first of every pair; a short queue shows both on
@@ -312,6 +260,12 @@ final class RenderView: NSView {
     override init(frame: NSRect) {
         readyPool = ReadyTexturePool(device: device, capacity: 3)
         super.init(frame: frame)
+        let defaults = UserDefaults.standard
+        defaults.set(outputResolution.rawValue, forKey: "outputResolution")
+        defaults.set(sharpness, forKey: "upscaleSharpness")
+        defaults.removeObject(forKey: "upscalingMode")
+        defaults.removeObject(forKey: "targetResolution")
+        defaults.removeObject(forKey: "rcasSharpness")
         frameInterpolator.onOutput = { [weak self] output in
             self?.enqueueInterpolated(output)
         }
@@ -324,7 +278,7 @@ final class RenderView: NSView {
             let count = FrameGenerationPlan.realOnlyOutputCount(
                 frameGenerationActive: generationActive)
             for _ in 0..<count {
-                self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace)
+                self.enqueue(pixelBuffer, decodeAt: pts.seconds, trace: trace, isInterpolated: false)
             }
         }
         if frameGeneration { _ = frameInterpolator.start() }
@@ -341,7 +295,7 @@ final class RenderView: NSView {
         }
         metalLayer.framebufferOnly = true
         metalLayer.isOpaque = true
-        metalLayer.contentsGravity = .resize
+        metalLayer.contentsGravity = outputResolution == .native ? .resizeAspect : .resize
         metalLayer.maximumDrawableCount = 3
         metalLayer.allowsNextDrawableTimeout = true
         metalLayer.displaySyncEnabled = !lowLatency
@@ -351,17 +305,6 @@ final class RenderView: NSView {
         // drawableSize is set by cacheGeometry() once the view has a window and a backing scale.
 
         let lib = try! device.makeLibrary(source: shaderSource, options: nil)
-        let pd = MTLRenderPipelineDescriptor()
-        pd.vertexFunction = lib.makeFunction(name: "vmain")
-        pd.fragmentFunction = lib.makeFunction(name: "fmain")
-        pd.colorAttachments[0].pixelFormat = .rgba16Float
-        pipeline = try! device.makeRenderPipelineState(descriptor: pd)
-        let ppd = MTLRenderPipelineDescriptor()
-        ppd.vertexFunction = lib.makeFunction(name: "vmain")
-        ppd.fragmentFunction = lib.makeFunction(name: "pfrag")
-        ppd.colorAttachments[0].pixelFormat = .rgba16Float
-        presentPipeline = try! device.makeRenderPipelineState(descriptor: ppd)
-        ppd.fragmentFunction = lib.makeFunction(name: "fitfrag")
         let fitsdr = MTLRenderPipelineDescriptor()
         fitsdr.vertexFunction = lib.makeFunction(name: "vmain")
         fitsdr.fragmentFunction = lib.makeFunction(name: "fitfrag")
@@ -377,11 +320,6 @@ final class RenderView: NSView {
         clpd.fragmentFunction = lib.makeFunction(name: "clearfrag")
         clpd.colorAttachments[0].pixelFormat = .rgba16Float
         clearPipeline = try! device.makeRenderPipelineState(descriptor: clpd)
-        let cepd = MTLRenderPipelineDescriptor()
-        cepd.vertexFunction = lib.makeFunction(name: "vmain")
-        cepd.fragmentFunction = lib.makeFunction(name: "clearfragEncoded")
-        cepd.colorAttachments[0].pixelFormat = .rgba16Float
-        clearPipelineEncoded = try! device.makeRenderPipelineState(descriptor: cepd)
         let ewpd = MTLRenderPipelineDescriptor()
         ewpd.vertexFunction = lib.makeFunction(name: "vmain")
         ewpd.fragmentFunction = lib.makeFunction(name: "ewaLanczos")
@@ -392,31 +330,21 @@ final class RenderView: NSView {
         esdrpd.colorAttachments[0].pixelFormat = .rgba16Float
         ewaSDRPipeline = try! device.makeRenderPipelineState(descriptor: esdrpd)
         ewaPipeline = try! device.makeRenderPipelineState(descriptor: ewpd)
-        let lvpd = MTLRenderPipelineDescriptor()
-        lvpd.vertexFunction = lib.makeFunction(name: "vmain")
-        lvpd.fragmentFunction = lib.makeFunction(name: "lanczosVfrag")
-        lvpd.colorAttachments[0].pixelFormat = .rgba16Float
-        lanczosVPipeline = try! device.makeRenderPipelineState(descriptor: lvpd)
         let cpd = MTLRenderPipelineDescriptor()
         cpd.vertexFunction = lib.makeFunction(name: "vmain")
         cpd.fragmentFunction = lib.makeFunction(name: "copyfrag")
         cpd.colorAttachments[0].pixelFormat = .bgra8Unorm
         copyPipeline = try! device.makeRenderPipelineState(descriptor: cpd)
+        let cfloat = MTLRenderPipelineDescriptor()
+        cfloat.vertexFunction = lib.makeFunction(name: "vmain")
+        cfloat.fragmentFunction = lib.makeFunction(name: "copyfrag")
+        cfloat.colorAttachments[0].pixelFormat = .rgba16Float
+        copyPipelineFloat = try! device.makeRenderPipelineState(descriptor: cfloat)
         let chdr = MTLRenderPipelineDescriptor()
         chdr.vertexFunction = lib.makeFunction(name: "vmain")
         chdr.fragmentFunction = lib.makeFunction(name: "copyfragHDR")
         chdr.colorAttachments[0].pixelFormat = .rgba16Float
         copyPipelineHDR = try! device.makeRenderPipelineState(descriptor: chdr)
-        let epd = MTLRenderPipelineDescriptor()
-        epd.vertexFunction = lib.makeFunction(name: "vmain")
-        epd.fragmentFunction = lib.makeFunction(name: "easu")
-        epd.colorAttachments[0].pixelFormat = .rgba16Float
-        easuPipeline = try! device.makeRenderPipelineState(descriptor: epd)
-        let rpd = MTLRenderPipelineDescriptor()
-        rpd.vertexFunction = lib.makeFunction(name: "vmain")
-        rpd.fragmentFunction = lib.makeFunction(name: "rcas")
-        rpd.colorAttachments[0].pixelFormat = .rgba16Float
-        rcasPipeline = try! device.makeRenderPipelineState(descriptor: rpd)
 
         wantsLayer = true
         layer = metalLayer
@@ -529,9 +457,8 @@ final class RenderView: NSView {
                     self.lock.lock()
                     if self.renderStop { self.lock.unlock(); stop = true; return }
                     let hasPending = !self.pending.isEmpty
-                    let mode = self.upscalingMode
-                    let resolution = self.targetResolution.outputSize(for: self.cachedDrawableSize)
-                    let out = mode == .off ? self.cachedDrawableSize : resolution
+                    let resolution = self.outputResolution
+                    let out = resolution.size
                     let hdr = self.hdrActive
                     let generation = self.settingsGeneration
                     let can = self.cachedHasWindow
@@ -558,7 +485,7 @@ final class RenderView: NSView {
                     var frame = self.pending.removeFirst()
                     self.lock.unlock()
                     frame.emittedAt = CACurrentMediaTime()
-                    if let readyFrame = self.preRender(frame: frame, slot: slot, out: out, mode: mode) {
+                    if let readyFrame = self.preRender(frame: frame, slot: slot, out: out, resolution: resolution) {
                         self.lock.lock()
                         guard generation == self.settingsGeneration else {
                             self.lock.unlock()
@@ -715,30 +642,19 @@ final class RenderView: NSView {
         print("render: frame generation \(on ? "on · 60→120 FPS" : "off")")
         onSettingsChanged?()
     }
-    func setUpscaling(_ on: Bool) {
-        setUpscalingMode(on ? .clear : .off)
-    }
-
-    func setUpscalingMode(_ mode: UpscalingMode) {
+    func setOutputResolution(_ resolution: OutputResolution) {
         lock.lock()
-        guard mode != upscalingMode else { lock.unlock(); return }
-        upscalingMode = mode
+        guard resolution != outputResolution else { lock.unlock(); return }
+        outputResolution = resolution
         lock.unlock()
-        UserDefaults.standard.set(mode.rawValue, forKey: "upscalingMode")
+        UserDefaults.standard.set(resolution.rawValue, forKey: "outputResolution")
+        print("render: output resolution \(resolution.label)")
+        if Thread.isMainThread {
+            cacheGeometry()
+        } else {
+            DispatchQueue.main.async { [weak self] in self?.cacheGeometry() }
+        }
         resetPipelineState()
-        print("render: upscaling \(mode.rawValue)")
-        onSettingsChanged?()
-    }
-
-    func setTargetResolution(_ resolution: TargetResolution) {
-        lock.lock()
-        guard resolution != targetResolution else { lock.unlock(); return }
-        targetResolution = resolution
-        let active = upscalingMode != .off
-        lock.unlock()
-        UserDefaults.standard.set(resolution.rawValue, forKey: "targetResolution")
-        if active { resetPipelineState() }
-        print("render: target resolution \(resolution.label)")
         onSettingsChanged?()
     }
 
@@ -748,11 +664,21 @@ final class RenderView: NSView {
         guard clamped != sharpness else { lock.unlock(); return }
         sharpness = clamped
         lock.unlock()
-        UserDefaults.standard.set(clamped, forKey: "rcasSharpness")
+        UserDefaults.standard.set(clamped, forKey: "upscaleSharpness")
         print(String(format: "render: RCAS sharpness %.2f", clamped))
         onSettingsChanged?()
     }
 
+    func resetSettings() {
+        setCleanup(SettingsDefaults.cleanup)
+        setLowLatency(SettingsDefaults.lowLatency)
+        setFrameGeneration(SettingsDefaults.frameGeneration)
+        setOutputResolution(SettingsDefaults.outputResolution)
+        setSharpness(SettingsDefaults.sharpness)
+        setHUDEnabled(SettingsDefaults.hudEnabled)
+        setHUDOpacity(SettingsDefaults.hudOpacity)
+    }
+
     private func resetPipelineState() {
         lock.lock()
         settingsGeneration += 1
@@ -763,9 +689,6 @@ final class RenderView: NSView {
         ready.removeAll(keepingCapacity: true)
         pending.removeAll(keepingCapacity: true)
         lowLatencyPacer.reset()
-        easuTexture = nil
-        spatialScaler = nil
-        spatialKey = ""
         lock.unlock()
         for frame in discarded { releaseSlot(frame.slot) }
         preRenderWake.signal()
@@ -951,11 +874,17 @@ final class RenderView: NSView {
         cachedBackingScale = scale
         lock.unlock()
 
+        let native = outputResolution == .native
         let oldLayerContentsScale = metalLayer.contentsScale
         let oldDrawable = metalLayer.drawableSize
         metalLayer.contentsScale = scale
-        let pixelWidth = max(1, Int((bounds.width * scale).rounded()))
-        let pixelHeight = max(1, Int((bounds.height * scale).rounded()))
+        metalLayer.contentsGravity = native ? .resizeAspect : .resize
+        let pixelWidth = native
+            ? outputResolution.size.width
+            : max(1, Int((bounds.width * scale).rounded()))
+        let pixelHeight = native
+            ? outputResolution.size.height
+            : max(1, Int((bounds.height * scale).rounded()))
         let size = CGSize(width: pixelWidth, height: pixelHeight)
         metalLayer.drawableSize = size
         lock.lock()
@@ -965,10 +894,11 @@ final class RenderView: NSView {
                                    Int(metalLayer.drawableSize.height.rounded()))
         lock.unlock()
         if oldScale != scale || abs(oldDrawable.width - size.width) > 1 || abs(oldDrawable.height - size.height) > 1 {
-            print(String(format: "render: geometry bounds=%.0fx%.0f backing=%.2f contentsScale %.1f -> %.1f drawable=%.0fx%.0f -> %.0fx%.0f",
+            print(String(format: "render: geometry bounds=%.0fx%.0f backing=%.2f contentsScale %.1f -> %.1f drawable=%.0fx%.0f -> %.0fx%.0f gravity=%@",
                          bounds.width, bounds.height, scale,
                          oldLayerContentsScale, metalLayer.contentsScale,
-                         oldDrawable.width, oldDrawable.height, size.width, size.height))
+                         oldDrawable.width, oldDrawable.height, size.width, size.height,
+                         native ? "resizeAspect" : "resize"))
         }
     }
 
@@ -1131,7 +1061,7 @@ final class RenderView: NSView {
                                      receivedAt: receivedAt > 0 ? receivedAt : decodeAt)
             return
         }
-        enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace)
+        enqueue(pixelBuffer, decodeAt: decodeAt, trace: trace, isInterpolated: false)
     }
 
     private func enqueueInterpolated(_ output: FrameInterpolator.Output) {
@@ -1139,12 +1069,13 @@ final class RenderView: NSView {
         let interpolatedTrace = FrameTrace(receivedAt: receivedAt,
                                            decodedAt: output.interpolatedPTS.seconds)
         enqueue(output.interpolated, decodeAt: output.interpolatedPTS.seconds,
-                trace: interpolatedTrace)
+                trace: interpolatedTrace, isInterpolated: output.isInterpolated)
         let realTrace = FrameTrace(receivedAt: receivedAt, decodedAt: output.realPTS.seconds)
-        enqueue(output.real, decodeAt: output.realPTS.seconds, trace: realTrace)
+        enqueue(output.real, decodeAt: output.realPTS.seconds, trace: realTrace, isInterpolated: false)
     }
 
-    private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval, trace: FrameTrace) {
+    private func enqueue(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval, trace: FrameTrace,
+                         isInterpolated: Bool) {
         let now = CACurrentMediaTime()
         trace.markEnqueued(now)
         lock.lock()
@@ -1181,7 +1112,8 @@ final class RenderView: NSView {
             }
         }
         if pending.count + ready.count < queueLimit {
-            pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace, emittedAt: now))
+            pending.append(QueuedFrame(buffer: pixelBuffer, decodeAt: decodeAt, trace: trace,
+                                       isInterpolated: isInterpolated, emittedAt: now))
         }
         queuePeak = max(queuePeak, pending.count + ready.count)
         preRenderWake.signal()
@@ -1312,10 +1244,21 @@ final class RenderView: NSView {
             configureEDR(isPQ)
         }
         let siting = attachment(kCVImageBufferChromaLocationTopFieldKey)
+        let debug = Self.chromaDebug
+        let chromaShift = debug.shift(for: siting,
+                                      leftLocation: kCVImageBufferChromaLocation_Left as String)
+        let neutralChroma: Float = debug.neutralChroma ? 1 : 0
         // H.264/HEVC 4:2:0 is left-sited by default. The shader assumes centred siting, so a
         // Left-sited chroma places the 960-wide sample at the left luma column, so its
         // centre is a quarter chroma texel to the right of the luma sample.
-        let chromaShift: Float = siting == (kCVImageBufferChromaLocation_Left as String) ? 0.25 : 0
+        if isPQ {
+            Self.hdrWarningLock.lock()
+            if !Self.loggedHDRSiting {
+                Self.loggedHDRSiting = true
+                print("render: HDR chroma siting \(siting ?? "<nil>"), shift \(chromaShift), neutral \(Int(neutralChroma))")
+            }
+            Self.hdrWarningLock.unlock()
+        }
         var is2020 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
         if tenBit && isPQ && matrix == nil {
             Self.hdrWarningLock.lock()
@@ -1342,97 +1285,27 @@ final class RenderView: NSView {
             simd_float3(2 * (1 - kr), -2 * (1 - kr) * kr / kg, 0) * sc))
         return FrameInfo(
             uniforms: Uniforms(m: m, offset: simd_float3(yOff, cOff, cOff),
-                               chroma: simd_float4(chromaShift, 0, 0, 0), scale: sampleScale),
+                               chroma: simd_float4(chromaShift, neutralChroma, 0, 0), scale: sampleScale),
             clearUniforms: ClearUniforms(m: m, offset: simd_float3(yOff, cOff, cOff),
-                                         chroma: simd_float4(chromaShift, 0, 0, 0),
+                                         chroma: simd_float4(chromaShift, neutralChroma, 0, 0),
                                          scale: sampleScale, hdr: isPQ ? 1 : 0, cleanup: 0),
             isTenBit: tenBit, isHDR: isPQ)
     }
 
     // MARK: - Drawing
 
-    private func spatialTarget(inputWidth: Int, inputHeight: Int,
-                               outputWidth: Int, outputHeight: Int,
-                               hdr: Bool) -> MTLFXSpatialScaler? {
-        guard clearSpatialEnabled else { return nil }
-        let key = "\(inputWidth)x\(inputHeight):\(outputWidth)x\(outputHeight):\(hdr ? "hdr" : "sdr")"
-        if key == spatialKey { return spatialScaler }
-        spatialKey = key
-        spatialScaler = nil
-
-        let descriptor = MTLFXSpatialScalerDescriptor()
-        descriptor.inputWidth = inputWidth
-        descriptor.inputHeight = inputHeight
-        descriptor.outputWidth = outputWidth
-        descriptor.outputHeight = outputHeight
-        descriptor.colorTextureFormat = .rgba16Float
-        descriptor.outputTextureFormat = .rgba16Float
-        descriptor.colorProcessingMode = hdr ? .hdr : .perceptual
-        guard let scaler = descriptor.makeSpatialScaler(device: device) else {
-            print("render: MTLFXSpatialScaler unavailable for \(key); Clear falls back to EWA")
-            return nil
-        }
-        spatialScaler = scaler
-        return scaler
-    }
-
-    private func easuTargetTexture(width: Int, height: Int) -> MTLTexture? {
-        lock.lock()
-        defer { lock.unlock() }
-        if let easuTexture, easuTexture.width == width, easuTexture.height == height {
-            return easuTexture
-        }
-        let desc = MTLTextureDescriptor.texture2DDescriptor(
-            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
-        desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
-        desc.storageMode = .private
-        easuTexture = device.makeTexture(descriptor: desc)
-        return easuTexture
-    }
-
-    private func lanczosTargetTexture(width: Int, height: Int) -> MTLTexture? {
-        lock.lock()
-        defer { lock.unlock() }
-        if let lanczosTexture, lanczosTexture.width == width, lanczosTexture.height == height {
-            return lanczosTexture
-        }
-        let desc = MTLTextureDescriptor.texture2DDescriptor(
-            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
-        desc.usage = [.renderTarget, .shaderRead]
-        desc.storageMode = .private
-        lanczosTexture = device.makeTexture(descriptor: desc)
-        return lanczosTexture
-    }
 
-    private func horizontalTargetTexture(width: Int, height: Int) -> MTLTexture? {
-        lock.lock()
-        defer { lock.unlock() }
-        if let horizontalTexture, horizontalTexture.width == width,
-           horizontalTexture.height == height {
-            return horizontalTexture
-        }
-        let desc = MTLTextureDescriptor.texture2DDescriptor(
-            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
-        desc.usage = [.renderTarget, .shaderRead]
-        desc.storageMode = .private
-        horizontalTexture = device.makeTexture(descriptor: desc)
-        return horizontalTexture
-    }
-
-    /// Pre-render: decoded planes -> artifact clean-up -> one output-sized scale. Catmull-Rom
-    /// reads a 1080p RGB intermediate; EASU reads the decoded planes directly and RCAS sharpens
-    /// the target-size result. The display link only blits the finished texture.
+    /// Pre-render: decoded planes -> Clear colour conversion at 1080p -> one output-sized step.
+    /// Native copies the encoded RGB result unchanged; Clear uses EWA Lanczos into 1440p/4K.
     private func preRender(frame: QueuedFrame, slot: ReadyTexturePool.Slot,
-                           out: (width: Int, height: Int), mode: UpscalingMode) -> ReadyFrame? {
-        let crisp = mode == .crisp
-        let clear = mode == .clear
+                           out: (width: Int, height: Int), resolution: OutputResolution) -> ReadyFrame? {
+        let native = resolution == .native
         let pb = frame.buffer
         let submittedAt = frame.submittedAt
         frame.trace.markRenderStarted(CACurrentMediaTime())
         lock.lock()
         taken += 1
         let cleaning = cleanup
-        let rcasSharpness = Float(sharpness)
         lock.unlock()
         guard let info = describe(pb) else {
             if !warnedFormat {
@@ -1444,11 +1317,9 @@ final class RenderView: NSView {
             lock.unlock()
             return nil
         }
+        let cleaned = cleaning && !info.isTenBit
 
         let srcW = CVPixelBufferGetWidth(pb), srcH = CVPixelBufferGetHeight(pb)
-        let spatial = clear ? spatialTarget(inputWidth: srcW, inputHeight: srcH,
-                                            outputWidth: out.width, outputHeight: out.height,
-                                            hdr: info.isHDR) : nil
         let tenBit = info.isTenBit
         let lumaFormat: MTLPixelFormat = tenBit ? .r16Unorm : .r8Unorm
         let chromaFormat: MTLPixelFormat = tenBit ? .rg16Unorm : .rg8Unorm
@@ -1471,7 +1342,7 @@ final class RenderView: NSView {
             lock.unlock()
             return nil
         }
-        var luma = decodedLuma, chroma = decodedChroma
+        let luma = decodedLuma, chroma = decodedChroma
         guard let cb = queue.makeCommandBuffer() else {
             lock.lock()
             failCommandBuffer += 1
@@ -1479,74 +1350,43 @@ final class RenderView: NSView {
             return nil
         }
 
-        // Clean-up runs first on the decoded planes. Crisp skips it: the probe's EASU+RCAS
-        // numbers and 400% crops were measured on raw planes, and the deband pass visibly softens
-        // 1080p text before upscaling.
-        var cleaned = false
-        let useCleaner = cleaning && !info.isTenBit && mode != .clear
-        if useCleaner {
-            if let (l, c) = cleaner?.encode(cb, luma: luma, chroma: chroma, bits: 8) {
-                (luma, chroma) = (l, c)
-                cleaned = true
-            } else if cleaner == nil, !warnedCleaner {
-                warnedCleaner = true
-                print("render: artifact clean-up unavailable; presenting the decoded planes")
-            }
+        let presentDesc = MTLTextureDescriptor.texture2DDescriptor(
+            pixelFormat: .rgba16Float, width: srcW, height: srcH, mipmapped: false)
+        presentDesc.usage = [.renderTarget, .shaderRead]
+        presentDesc.storageMode = .private
+        if presentTexture?.width != srcW || presentTexture?.height != srcH {
+            presentTexture = device.makeTexture(descriptor: presentDesc)
+        }
+        guard let presentTexture else {
+            lock.lock()
+            failTexture += 1
+            lock.unlock()
+            return nil
         }
 
-        if !crisp {
-            let presentDesc = MTLTextureDescriptor.texture2DDescriptor(
-                pixelFormat: .rgba16Float, width: srcW, height: srcH, mipmapped: false)
-            presentDesc.usage = [.renderTarget, .shaderRead]
-            presentDesc.storageMode = .private
-            if presentTexture?.width != srcW || presentTexture?.height != srcH {
-                presentTexture = device.makeTexture(descriptor: presentDesc)
-            }
-            guard let presentTexture else {
-                lock.lock()
-                failTexture += 1
-                lock.unlock()
-                return nil
-            }
-
-            // Pass 1: YCbCr -> encoded RGB at the stream's native 1080p.
-            let decodePass = MTLRenderPassDescriptor()
-            decodePass.colorAttachments[0].texture = presentTexture
-            decodePass.colorAttachments[0].loadAction = .dontCare
-            decodePass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
-            decodePass.colorAttachments[0].storeAction = .store
-            guard let decodeEncoder = cb.makeRenderCommandEncoder(descriptor: decodePass) else {
-                lock.lock()
-                failEncoder += 1
-                lock.unlock()
-                return nil
-            }
-            var uniforms = info.uniforms
-            var clearUniforms = info.clearUniforms
-            clearUniforms.cleanup = cleaning && !info.isTenBit ? 1 : 0
-            let encodedClear = clear && spatial != nil
-            decodeEncoder.setRenderPipelineState(clear ? (encodedClear ? clearPipelineEncoded : clearPipeline) : pipeline)
-            decodeEncoder.setFragmentTexture(luma, index: 0)
-            decodeEncoder.setFragmentTexture(chroma, index: 1)
-            if clear && encodedClear {
-                decodeEncoder.setFragmentBuffer(sdrTransferLut, offset: 0, index: 2)
-
-            }
-            decodeEncoder.setFragmentBuffer(sdrForwardLut, offset: 0, index: 1)
-            if clear {
-                decodeEncoder.setFragmentBytes(&clearUniforms,
-                                               length: MemoryLayout<ClearUniforms>.stride,
-                                               index: 0)
-            } else {
-                decodeEncoder.setFragmentBytes(&uniforms,
-                                               length: MemoryLayout<Uniforms>.stride,
-                                               index: 0)
-            }
-            decodeEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
-            decodeEncoder.endEncoding()
+        let decodePass = MTLRenderPassDescriptor()
+        decodePass.colorAttachments[0].texture = presentTexture
+        decodePass.colorAttachments[0].loadAction = .dontCare
+        decodePass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
+        decodePass.colorAttachments[0].storeAction = .store
+        guard let decodeEncoder = cb.makeRenderCommandEncoder(descriptor: decodePass) else {
+            lock.lock()
+            failEncoder += 1
+            lock.unlock()
+            return nil
         }
+        var clearUniforms = info.clearUniforms
+        clearUniforms.cleanup = cleaned ? 1 : 0
+        decodeEncoder.setRenderPipelineState(clearPipeline)
+        decodeEncoder.setFragmentTexture(luma, index: 0)
+        decodeEncoder.setFragmentTexture(chroma, index: 1)
+        decodeEncoder.setFragmentBuffer(sdrForwardLut, offset: 0, index: 1)
+        decodeEncoder.setFragmentBytes(&clearUniforms,
+                                       length: MemoryLayout<ClearUniforms>.stride,
+                                       index: 0)
+        decodeEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
+        decodeEncoder.endEncoding()
 
-        // Pass 2: exactly one high-quality scale into the ready texture, letterboxed to 16:9.
         let outW = out.width, outH = out.height
         var viewW = outW
         var viewH = Int(Double(outW) * Double(srcH) / Double(srcW))
@@ -1556,119 +1396,43 @@ final class RenderView: NSView {
         }
         let originX = (outW - viewW) / 2
         let originY = (outH - viewH) / 2
-        if crisp {
-            guard let easu = easuTargetTexture(width: outW, height: outH) else {
-                lock.lock()
-                failTexture += 1
-                lock.unlock()
-                return nil
-            }
-            let easuPass = MTLRenderPassDescriptor()
-            easuPass.colorAttachments[0].texture = easu
-            easuPass.colorAttachments[0].loadAction = .dontCare
-            easuPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
-            easuPass.colorAttachments[0].storeAction = .store
-            guard let easuEncoder = cb.makeRenderCommandEncoder(descriptor: easuPass) else {
-                lock.lock()
-                failEncoder += 1
-                lock.unlock()
-                return nil
-            }
-            var uniforms = info.uniforms
-            easuEncoder.setViewport(MTLViewport(
-                originX: Double(originX), originY: Double(originY),
-                width: Double(viewW), height: Double(viewH), znear: 0, zfar: 1))
-            easuEncoder.setRenderPipelineState(easuPipeline)
-            easuEncoder.setFragmentTexture(luma, index: 0)
-            easuEncoder.setFragmentTexture(chroma, index: 1)
-            easuEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
-            easuEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
-            easuEncoder.endEncoding()
-
-            let rcasPass = MTLRenderPassDescriptor()
-            rcasPass.colorAttachments[0].texture = slot.texture
-            rcasPass.colorAttachments[0].loadAction = .dontCare
-            rcasPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
-            rcasPass.colorAttachments[0].storeAction = .store
-            guard let rcasEncoder = cb.makeRenderCommandEncoder(descriptor: rcasPass) else {
-                lock.lock()
-                failEncoder += 1
-                lock.unlock()
-                return nil
-            }
-            rcasEncoder.setViewport(MTLViewport(
-                originX: 0, originY: 0, width: Double(outW), height: Double(outH),
-                znear: 0, zfar: 1))
-            rcasEncoder.setRenderPipelineState(rcasPipeline)
-            rcasEncoder.setFragmentTexture(easu, index: 0)
-            // Clear uses 0.25; Crisp's stored value defaults to the same light pass.
-            // HDR-peak numbers were measured at 0.2, so run the probe again when changing this.
-            var rcas = RcasUniforms(sharpness: rcasSharpness, hdr: info.isHDR ? 1 : 0)
-            rcasEncoder.setFragmentBytes(&rcas, length: MemoryLayout<RcasUniforms>.stride, index: 0)
-            rcasEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
-            rcasEncoder.endEncoding()
-        } else if clear {
-            if let scaler = spatial {
-                scaler.colorTexture = presentTexture
-                scaler.outputTexture = slot.texture
-                scaler.encode(commandBuffer: cb)
-            } else {
-                let ewaPass = MTLRenderPassDescriptor()
-                ewaPass.colorAttachments[0].texture = slot.texture
-                ewaPass.colorAttachments[0].loadAction = .dontCare
-                ewaPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
-                ewaPass.colorAttachments[0].storeAction = .store
-                guard let ewa = cb.makeRenderCommandEncoder(descriptor: ewaPass) else {
-                    lock.lock(); failEncoder += 1; lock.unlock(); return nil
-                }
-                ewa.setViewport(MTLViewport(
-                    originX: Double(originX), originY: Double(originY),
-                    width: Double(viewW), height: Double(viewH), znear: 0, zfar: 1))
-                ewa.setRenderPipelineState(info.isHDR ? ewaPipeline : ewaSDRPipeline)
-                ewa.setFragmentTexture(presentTexture!, index: 0)
-                ewa.setFragmentBuffer(jincLut, offset: 0, index: 1)
-                ewa.setFragmentBuffer(sdrTransferLut, offset: 0, index: 2)
-                var scale = ClearScaleUniforms(hdr: info.isHDR ? 1 : 0)
-                ewa.setFragmentBytes(&scale, length: MemoryLayout<ClearScaleUniforms>.stride, index: 0)
-                ewa.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
-                ewa.endEncoding()
-            }
+        let scalePass = MTLRenderPassDescriptor()
+        scalePass.colorAttachments[0].texture = slot.texture
+        scalePass.colorAttachments[0].loadAction = .dontCare
+        scalePass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
+        scalePass.colorAttachments[0].storeAction = .store
+        guard let scaleEncoder = cb.makeRenderCommandEncoder(descriptor: scalePass) else {
+            lock.lock()
+            failEncoder += 1
+            lock.unlock()
+            return nil
+        }
+        scaleEncoder.setViewport(MTLViewport(
+            originX: Double(originX), originY: Double(originY),
+            width: Double(viewW), height: Double(viewH), znear: 0, zfar: 1))
+        if native {
+            scaleEncoder.setRenderPipelineState(copyPipelineFloat)
+            scaleEncoder.setFragmentTexture(presentTexture, index: 0)
         } else {
-            let presentPass = MTLRenderPassDescriptor()
-            presentPass.colorAttachments[0].texture = slot.texture
-            presentPass.colorAttachments[0].loadAction = .dontCare
-            presentPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
-            presentPass.colorAttachments[0].storeAction = .store
-            guard let presentEncoder = cb.makeRenderCommandEncoder(descriptor: presentPass) else {
-                lock.lock()
-                failEncoder += 1
-                lock.unlock()
-                return nil
-            }
-            presentEncoder.setViewport(MTLViewport(
-                originX: Double(originX), originY: Double(originY),
-                width: Double(viewW), height: Double(viewH), znear: 0, zfar: 1))
-            presentEncoder.setRenderPipelineState(presentPipeline)
-            presentEncoder.setFragmentTexture(presentTexture, index: 0)
-            presentEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
-            presentEncoder.endEncoding()
+            scaleEncoder.setRenderPipelineState(info.isHDR ? ewaPipeline : ewaSDRPipeline)
+            scaleEncoder.setFragmentTexture(presentTexture, index: 0)
+            scaleEncoder.setFragmentBuffer(jincLut, offset: 0, index: 1)
+            scaleEncoder.setFragmentBuffer(sdrTransferLut, offset: 0, index: 2)
+            var scale = ClearScaleUniforms(hdr: info.isHDR ? 1 : 0)
+            scaleEncoder.setFragmentBytes(&scale, length: MemoryLayout<ClearScaleUniforms>.stride, index: 0)
         }
-        let outSize = (outW, outH)
+        scaleEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
+        scaleEncoder.endEncoding()
 
-        let scaleLabel = outH >= 2000 ? "4K" : "1440p"
-        let pipelineName: String
-        switch mode {
-        case .crisp: pipelineName = "EASU+RCAS \(scaleLabel)"
-        case .clear: pipelineName = spatial != nil ? "Clear + MetalFX \(scaleLabel)" : "Clear \(scaleLabel)"
-        case .off: pipelineName = "Catmull-Rom"
-        }
-        let modeLine = "native \(srcH)p60 \(info.isHDR ? "HDR10" : "SDR")" + (cleaned ? " clean" : "") + " · " + pipelineName
+        let outSize = (outW, outH)
+        let modeLine = "native \(srcH)p60 \(info.isHDR ? "HDR10" : "SDR")"
+            + (cleaned ? " clean" : "") + " · "
+            + (native ? "\(resolution.label) \(resolution.size.width)x\(resolution.size.height)"
+                      : "Clear \(resolution.label) \(outW)x\(outH)")
         cb.addCompletedHandler { [weak self] cb in
-            _ = (lumaRef, chromaRef, pb)  // keep the source frame alive until the GPU is done with it
+            _ = (lumaRef, chromaRef, pb)
             let gpuStart = cb.gpuStartTime
             let gpuEnd = cb.gpuEndTime
-            // The pre-render latency is decode -> GPU end; presentReady records its own gpu→pres
-            // from the blit command buffer.
             let readyAt = gpuEnd > 0 ? gpuEnd : CACurrentMediaTime()
             let ms = gpuEnd > 0 && gpuStart > 0 ? (gpuEnd - gpuStart) * 1000 : 0
             let latency = (readyAt - submittedAt) * 1000
@@ -1695,14 +1459,12 @@ final class RenderView: NSView {
         frame.trace.markCommitted(CACurrentMediaTime())
         cb.commit()
         return ReadyFrame(frame: frame, slot: slot, out: (width: outW, height: outH),
-                          view: (x: originX, y: originY, width: viewW, height: viewH), mode: mode)
+                          view: (x: originX, y: originY, width: viewW, height: viewH),
+                          resolution: resolution, isInterpolated: frame.isInterpolated)
     }
 
     private func presentReady(_ ready: ReadyFrame, drawable: CAMetalDrawable) -> Bool {
-        // An Off frame is already letterboxed into the drawable size captured at encode time.
-        // If geometry changed while it waited, drop it rather than fitting the old bars into the
-        // new drawable (which would show a shrunken, double-letterboxed picture).
-        if ready.mode == .off,
+        if ready.resolution == .native,
            drawable.texture.width != ready.out.width || drawable.texture.height != ready.out.height {
             releaseSlot(ready.slot)
             finishPresentReservation()
@@ -1750,7 +1512,9 @@ final class RenderView: NSView {
         if !exactCopy || hdrDrawable {
             lock.lock()
             let headroom = cachedEDRHeadroom
-            fitSharpness = !exactCopy && ready.mode == .clear ? Float(sharpness) : 0
+            fitSharpness = !exactCopy && ready.resolution != .native
+                ? Float(sharpness) * (hdrDrawable && ready.isInterpolated ? 0.30 : 1.0)
+                : 0
             lock.unlock()
             var fitUniforms = FitUniforms(
                 sharpness: fitSharpness,
@@ -1766,10 +1530,10 @@ final class RenderView: NSView {
             let contents = cachedLayerContentsScale
             let layerDrawable = cachedLayerDrawableSize
             lock.unlock()
-            print(String(format: "render: fit hdr=%d exactCopy=%d sharpness=%.2f in=%dx%d drawable=%dx%d mode=%@ format=%d bounds=%.0fx%.0f backing=%.2f contents=%.1f layerDrawable=%dx%d",
+            print(String(format: "render: fit hdr=%d exactCopy=%d sharpness=%.2f in=%dx%d drawable=%dx%d resolution=%@ format=%d bounds=%.0fx%.0f backing=%.2f contents=%.1f layerDrawable=%dx%d",
                          hdrDrawable ? 1 : 0, exactCopy ? 1 : 0, fitSharpness,
                          ready.out.width, ready.out.height, dstW, dstH,
-                         ready.mode.rawValue, drawable.texture.pixelFormat.rawValue,
+                         ready.resolution.rawValue, drawable.texture.pixelFormat.rawValue,
                          cb.width, cb.height, backing, contents,
                          layerDrawable.width, layerDrawable.height))
         }
@@ -1946,18 +1710,12 @@ final class RenderView: NSView {
         let shownFPS = Double(max(0, presentCallbacksNow - lastPresentCallbacksSample)) / dt
         lastPresentCallbacksSample = presentCallbacksNow
         let modeName = lowLatency ? "Low latency" : "VSync"
-        let upscaleName: String
-        let tier = targetResolution == .p2160 ? "4K" : "1440p"
-        switch upscalingMode {
-        case .crisp:
-            upscaleName = String(format: "Crisp %@ %d×%d S%.2f", tier, out.0, out.1, sharpness)
-        case .clear:
-            upscaleName = "Clear \(tier) \(out.0)×\(out.1)"
-        case .off:
-            upscaleName = "Off · Catmull \(out.0)×\(out.1)"
-        }
+        let upscaleName = outputResolution == .native
+            ? "Native \(outputResolution.size.width)×\(outputResolution.size.height)"
+            : "Clear \(outputResolution.label) \(out.0)×\(out.1)"
         let hdr = hdrActive
-        let frameGenActive = isFrameGenerationActive && !hdrActive
+        let frameGenActive = FrameGenerationPlan.isHUDActive(
+            enabled: frameGeneration, refreshHz: cachedMaxFPS, hdr: hdrActive)
         let fiMs = frameGenActive ? frameInterpolator.currentLatencyMs() : 0
         let pacerHoldNow = pacerHolds
         let pacerHoldDelta = pacerHoldNow - lastPacerHoldSample
diff --git a/Sources/PS5Stream/SettingsPanel.swift b/Sources/PS5Stream/SettingsPanel.swift
index 5ce3db8..ad60b36 100644
--- a/Sources/PS5Stream/SettingsPanel.swift
+++ b/Sources/PS5Stream/SettingsPanel.swift
@@ -1,7 +1,8 @@
-// The whole settings surface: native stream readout, upscaling/target resolution, Artifact
-// clean-up, latency, the in-app performance HUD, audio/microphone and controller vibration.
+// The whole settings surface: native stream readout, output resolution, Artifact clean-up,
+// latency, the in-app performance HUD, audio/microphone and controller vibration.
 
 import AppKit
+import FramePlanning
 
 final class SettingsPanel: NSVisualEffectView {
     private weak var renderView: RenderView?
@@ -24,10 +25,11 @@ final class SettingsPanel: NSVisualEffectView {
     private let frameGeneration = NSButton(checkboxWithTitle: "Frame generation (60→120)", target: nil, action: nil)
     private let frameGenerationNote = NSTextField(labelWithString: "")
     private let stream = NSTextField(labelWithString: "1080p60 · SDR")
-    private let upscaling = NSPopUpButton(frame: .zero, pullsDown: false)
-    private let targetResolution = NSPopUpButton(frame: .zero, pullsDown: false)
-    private let sharpness = NSSlider(value: 0.50, minValue: 0, maxValue: 0.85, target: nil, action: nil)
+    private let outputResolution = NSPopUpButton(frame: .zero, pullsDown: false)
+    private let sharpness = NSSlider(value: 0.50, minValue: 0, maxValue: 1, target: nil, action: nil)
     private let sharpnessNote = NSTextField(labelWithString: "")
+    private let reset = NSButton(title: "Reset to defaults", target: nil, action: nil)
+    private var sharpnessRow: NSView?
 
     init(renderView: RenderView) {
         self.renderView = renderView
@@ -61,18 +63,20 @@ final class SettingsPanel: NSVisualEffectView {
         }
         stream.textColor = .secondaryLabelColor
         stream.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
-        upscaling.addItems(withTitles: ["Off (Catmull)", "Crisp (EASU + RCAS)", "Clear (Lanczos 4K)"])
-        targetResolution.addItems(withTitles: ["1440p (1.33×)", "2160p (2.0×)"])
-        upscaling.target = self
-        upscaling.action = #selector(upscalingChanged)
-        targetResolution.target = self
-        targetResolution.action = #selector(targetResolutionChanged)
+        outputResolution.addItems(withTitles: OutputResolution.allCases.map(\.label))
+        outputResolution.target = self
+        outputResolution.action = #selector(outputResolutionChanged)
 
         sharpness.target = self
         sharpness.action = #selector(sharpnessChanged)
         sharpness.isContinuous = true
         sharpness.widthAnchor.constraint(equalToConstant: 200).isActive = true
 
+        reset.bezelStyle = .rounded
+        reset.controlSize = .small
+        reset.target = self
+        reset.action = #selector(resetToDefaults)
+
         cleanup.target = self; cleanup.action = #selector(toggled(_:))
         hud.target = self; hud.action = #selector(toggled(_:))
         mic.target = self; mic.action = #selector(toggled(_:))
@@ -110,18 +114,20 @@ final class SettingsPanel: NSVisualEffectView {
             return r
         }
 
+        let sharpnessRow = row("Sharpness", sharpness, sharpnessNote)
+        self.sharpnessRow = sharpnessRow
         let stack = NSStackView(views: [
             header,
             row("Stream", stream),
             row("Clean-up", cleanup),
             row("Latency", lowLatency, lowLatencyNote),
             row("Frame Gen", frameGeneration, frameGenerationNote),
-            row("Upscale", upscaling),
-            row("Target", targetResolution),
-            row("Sharpness", sharpness, sharpnessNote),
+            row("Resolution", outputResolution),
+            sharpnessRow,
             row("Monitor", hud, hudOpacity, hudNote),
             row("Audio", volume, volumeNote, mic),
             row("Controller", vibration, vibrationNote),
+            row("Reset", reset),
         ])
         stack.orientation = .vertical
         stack.alignment = .leading
@@ -153,20 +159,14 @@ final class SettingsPanel: NSVisualEffectView {
         lowLatencyNote.stringValue = v.lowLatency ? "On · may tear" : "Default off · VSync"
         frameGeneration.state = v.frameGeneration ? .on : .off
         frameGenerationNote.stringValue = v.frameGeneration
-            ? "On · 118–120 FPS"
-            : "Off · low-latency 60 FPS"
-        switch v.upscalingMode {
-        case .off: upscaling.selectItem(at: 0)
-        case .crisp: upscaling.selectItem(at: 1)
-        case .clear: upscaling.selectItem(at: 2)
+            ? "On · 118–120 FPS (SDR/HDR)"
+            : "Off · 60 FPS (SDR/HDR)"
+        if let index = OutputResolution.allCases.firstIndex(of: v.outputResolution) {
+            outputResolution.selectItem(at: index)
         }
-        targetResolution.selectItem(at: v.targetResolution == .p1440 ? 0 : 1)
         sharpness.floatValue = Float(v.sharpness)
-        if v.upscalingMode == .clear {
-            sharpnessNote.stringValue = String(format: "Luma RCAS %.2f · Clear", v.sharpness)
-        } else {
-            sharpnessNote.stringValue = String(format: "RCAS %.2f · 0 = off", v.sharpness)
-        }
+        sharpnessRow?.isHidden = v.outputResolution == .native
+        sharpnessNote.stringValue = String(format: "Luma RCAS %.2f · Clear", v.sharpness)
 
         let level = audioVolume?() ?? 1
         volume.floatValue = level
@@ -180,30 +180,27 @@ final class SettingsPanel: NSVisualEffectView {
             mic.state = .off
         }
 
-        let gain = (UserDefaults.standard.object(forKey: "vibration") as? NSNumber)?.floatValue ?? 0.2
+        let gain = (UserDefaults.standard.object(forKey: "vibration") as? NSNumber)?.floatValue ?? Float(SettingsDefaults.vibration)
         vibration.floatValue = min(max(gain, 0), 1)
         vibrationNote.stringValue = String(format: "Haptics %.0f%%", vibration.floatValue * 100)
     }
 
-    @objc private func upscalingChanged() {
-        switch upscaling.indexOfSelectedItem {
-        case 1: renderView?.setUpscalingMode(.crisp)
-        case 2: renderView?.setUpscalingMode(.clear)
-        default: renderView?.setUpscalingMode(.off)
-        }
-        done()
-    }
-
-    @objc private func targetResolutionChanged() {
-        renderView?.setTargetResolution(targetResolution.indexOfSelectedItem == 0 ? .p1440 : .p2160)
+    @objc private func outputResolutionChanged() {
+        let index = min(max(outputResolution.indexOfSelectedItem, 0), OutputResolution.allCases.count - 1)
+        renderView?.setOutputResolution(OutputResolution.allCases[index])
         done()
     }
 
     @objc private func sharpnessChanged() {
         renderView?.setSharpness(Double(sharpness.floatValue))
-        sharpnessNote.stringValue = renderView?.upscalingMode == .clear
-            ? String(format: "Luma RCAS %.2f · Clear", sharpness.floatValue)
-            : String(format: "RCAS %.2f · 0 = off", sharpness.floatValue)
+        sharpnessNote.stringValue = String(format: "Luma RCAS %.2f · Clear", sharpness.floatValue)
+    }
+
+    @objc private func resetToDefaults() {
+        renderView?.resetSettings()
+        setAudioVolume?(SettingsDefaults.audioVolume)
+        UserDefaults.standard.set(SettingsDefaults.vibration, forKey: "vibration")
+        done()
     }
 
     @objc private func toggled(_ b: NSButton) {
diff --git a/Sources/RenderShaders/ChromaDebug.swift b/Sources/RenderShaders/ChromaDebug.swift
new file mode 100644
index 0000000..810b328
--- /dev/null
+++ b/Sources/RenderShaders/ChromaDebug.swift
@@ -0,0 +1,27 @@
+import Foundation
+
+public struct ChromaDebugConfig: Equatable {
+    public var neutralChroma: Bool
+    public var shiftOverride: Float?
+
+    public init(neutralChroma: Bool = false, shiftOverride: Float? = nil) {
+        self.neutralChroma = neutralChroma
+        self.shiftOverride = shiftOverride
+    }
+
+    public static func fromEnvironment(_ environment: [String: String]) -> ChromaDebugConfig {
+        let neutralValue = environment["PS5STREAM_DEBUG_NEUTRAL_CHROMA"]?.lowercased()
+        let neutralChroma = neutralValue == "1" || neutralValue == "true" || neutralValue == "yes"
+        let shiftOverride = environment["PS5STREAM_DEBUG_CHROMA_SHIFT"]
+            .flatMap(Float.init)
+            .flatMap { value in
+                value.isFinite && value >= -1 && value <= 1 ? value : nil
+            }
+        return ChromaDebugConfig(neutralChroma: neutralChroma, shiftOverride: shiftOverride)
+    }
+
+    public func shift(for chromaLocation: String?, leftLocation: String) -> Float {
+        if let shiftOverride { return shiftOverride }
+        return chromaLocation == leftLocation ? 0.25 : 0
+    }
+}
diff --git a/Sources/RenderShaders/ClearShaderSource.swift b/Sources/RenderShaders/ClearShaderSource.swift
index a10cf4c..5737e22 100644
--- a/Sources/RenderShaders/ClearShaderSource.swift
+++ b/Sources/RenderShaders/ClearShaderSource.swift
@@ -1,6 +1,6 @@
-/// Clear path: linear-light single-pass Lanczos reconstruction, 4-tap chroma
-/// upsampling, and a light output-grid RCAS. Kept separate from the legacy
-/// shader so Off/Crisp keep their existing color contracts.
+/// Clear path: linear-light single-pass Lanczos reconstruction and 4-tap chroma upsampling.
+/// Native mode copies the same colour-converted 1080p result unchanged; EnhancementProbe
+/// retains the legacy shaders separately for offline comparisons.
 public let clearShaderSource = """
 struct ClearUniforms {
     float3x3 m;
@@ -185,6 +185,7 @@ fragment float4 clearfrag(VOut in [[stage_in]],
     constexpr sampler s(filter::linear, address::clamp_to_edge);
     float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
     float2 cr = chromaBicubic(chroma, luma, in.uv, cuv, u.hdr);
+    if (u.chroma.y > 0.5) { cr = float2(0.5); }
     float3 ycc = float3(luma.sample(s, in.uv).r, cr.r, cr.g) * u.scale - u.offset;
     float3 rgb = clamp(u.m * ycc, 0.0, 1.0);
     if (u.hdr > 0.5) { return float4(rgb, 1.0); }
@@ -197,33 +198,6 @@ fragment float4 clearfrag(VOut in [[stage_in]],
                         forward[clamp(uint(rgb.b * 4095.0), 0u, 4095u)]);
     return float4(lin, 1.0);
 }
-// Both SDR and HDR clear outputs stay in their perceptual encoded domain
-// (BT.1886 / PQ [0, 1]) until the final fit pass.
-fragment float4 clearfragEncoded(VOut in [[stage_in]],
-                                 texture2d<float> luma [[texture(0)]],
-                                 texture2d<float> chroma [[texture(1)]],
-                                 constant ClearUniforms &u [[buffer(0)]],
-                                 constant float *forward [[buffer(1)]],
-                                 constant float *transfer [[buffer(2)]]) {
-    constexpr sampler s(filter::linear, address::clamp_to_edge);
-    float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
-    float2 cr = chromaBicubic(chroma, luma, in.uv, cuv, u.hdr);
-    float3 ycc = float3(luma.sample(s, in.uv).r, cr.r, cr.g) * u.scale - u.offset;
-    float3 encoded = clamp(u.m * ycc, 0.0, 1.0);
-    if (u.hdr > 0.5) { return float4(encoded, 1.0); }
-    float3 rgb = clamp(encoded, 0.0, 1.0);
-    if (u.cleanup > 0.5) {
-        rgb = debandRGB(luma, chroma, in.uv, u);
-    }
-    float3 lin = float3(forward[clamp(uint(rgb.r * 4095.0), 0u, 4095u)],
-                        forward[clamp(uint(rgb.g * 4095.0), 0u, 4095u)],
-                        forward[clamp(uint(rgb.b * 4095.0), 0u, 4095u)]);
-    float3 v = float3(max(lin, 0.0));
-    float3 outColor = float3(transfer[clamp(uint(v.r * 4095.0), 0u, 4095u)],
-                             transfer[clamp(uint(v.g * 4095.0), 0u, 4095u)],
-                             transfer[clamp(uint(v.b * 4095.0), 0u, 4095u)]);
-    return float4(outColor, 1.0);
-}
 
 
 fragment float4 ewaLanczos(VOut in [[stage_in]],
diff --git a/Sources/RenderShaders/RenderShaderSource.swift b/Sources/RenderShaders/RenderShaderSource.swift
index 37db9d7..d018e57 100644
--- a/Sources/RenderShaders/RenderShaderSource.swift
+++ b/Sources/RenderShaders/RenderShaderSource.swift
@@ -54,24 +54,25 @@ fragment float4 fmain(VOut in [[stage_in]],
     // blur on colour edges: the faithful reconstruction of a 4:2:0 source. H.264/HEVC 4:2:0 is
     // left-sited by default; the shift lines it up with the centred luma samples.
     float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
-    float3 ycc = float3(luma.sample(s, in.uv).r, chroma.sample(s, cuv).rg) * u.scale - u.offset;
+    float2 cbcr = chroma.sample(s, cuv).rg;
+    if (u.chroma.y > 0.5) { cbcr = float2(0.5); }
+    float3 ycc = float3(luma.sample(s, in.uv).r, cbcr) * u.scale - u.offset;
     // Clamp before any transfer function: negative YUV excursions must never reach pow().
     float3 rgb = clamp(u.m * ycc, 0.0, 1.0);
     return float4(rgb, 1.0);
 }
 
-// Catmull-Rom is sharper than the compositor's bilinear stretch without Lanczos ringing.
+// Legacy reference resamplers, retained for EnhancementProbe comparisons only. The shipped
+// player uses Clear/EWA Lanczos and an exact native copy; these are not mode choices.
+
 static float4 catmullWeights(float t) {
     float t2 = t * t;
     float t3 = t2 * t;
     return float4(-0.5 * t + t2 - 0.5 * t3,
                   1.0 - 2.5 * t2 + 1.5 * t3,
-
                   0.5 * t + 2.0 * t2 - 1.5 * t3,
                   -0.5 * t2 + 0.5 * t3);
 }
-// Resample in PQ, not linear light: a -7.4% Catmull-Rom lobe on a 10->1000 nit
-// edge would subtract ~73 nits in linear light and produce a black halo.
 fragment float4 pfrag(VOut in [[stage_in]],
                       texture2d<float> src [[texture(0)]]) {
     constexpr sampler s(filter::nearest, address::clamp_to_edge);
@@ -97,68 +98,6 @@ fragment float4 pfrag(VOut in [[stage_in]],
     outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
     return float4(outColor, 1.0);
 }
-// Lanczos-3 is the clarity path: its six-tap kernel keeps more source frequency than
-// Catmull-Rom, so 1080p text arrives at 4K with less interpolation blur instead of
-// relying on an edge-contrast pass. Slightly more ringing; no RCAS.
-static float lanczosWeight(float x) {
-    x = abs(x);
-    if (x < 0.0001) { return 1.0; }
-    if (x >= 3.0) { return 0.0; }
-    const float pi = 3.14159265358979323846;
-    float px = pi * x;
-    return (sin(px) / px) * (sin(px / 3.0) / (px / 3.0));
-}
-static float lanczosSharpWeight(float x) {
-    return lanczosWeight(x / 0.98125058);
-}
-fragment float4 lanczosHfrag(VOut in [[stage_in]],
-                             texture2d<float> src [[texture(0)]]) {
-    constexpr sampler s(filter::nearest, address::clamp_to_edge);
-    float2 size = float2(src.get_width(), src.get_height());
-    float coord = in.uv.x * size.x - 0.5;
-    float base = floor(coord);
-    float f = coord - base;
-    float4 c = float4(0.0);
-    float wsum = 0.0;
-    for (int x = -2; x <= 3; ++x) {
-        float w = lanczosSharpWeight(f - float(x));
-        float2 uv = float2((base + float(x) + 0.5) / size.x, in.uv.y);
-        c += src.sample(s, clamp(uv, 0.0, 1.0)) * w;
-        wsum += w;
-    }
-    c /= max(wsum, 0.0001);
-    return float4(max(c.rgb, 0.0), 1.0);
-}
-fragment float4 lanczosVfrag(VOut in [[stage_in]],
-                             texture2d<float> src [[texture(0)]]) {
-    constexpr sampler s(filter::nearest, address::clamp_to_edge);
-    float2 size = float2(src.get_width(), src.get_height());
-    float coord = in.uv.y * size.y - 0.5;
-    float base = floor(coord);
-    float f = coord - base;
-    float4 c = float4(0.0);
-    float wsum = 0.0;
-    for (int y = -2; y <= 3; ++y) {
-        float w = lanczosSharpWeight(f - float(y));
-        float2 uv = float2(in.uv.x, (base + float(y) + 0.5) / size.y);
-        c += src.sample(s, clamp(uv, 0.0, 1.0)) * w;
-        wsum += w;
-    }
-    c /= max(wsum, 0.0001);
-    float lo = 1.0, hi = 0.0;
-    for (int y = 0; y < 2; ++y) {
-        for (int x = 0; x < 2; ++x) {
-            float2 uv = (base + float2(float(x), float(y)) + 0.5) / size;
-            float v = dot(src.sample(s, clamp(uv, 0.0, 1.0)).rgb, float3(0.2126, 0.7152, 0.0722));
-            lo = min(lo, v);
-            hi = max(hi, v);
-        }
-    }
-    float y = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));
-    float yc = mix(clamp(y, lo, hi), y, 0.2);
-    c.rgb += (yc - y);
-    return float4(max(c.rgb, 0.0), 1.0);
-}
 fragment float4 copyfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
     constexpr sampler s(filter::nearest, address::clamp_to_edge);
     float3 outColor = src.sample(s, in.uv).rgb;
````

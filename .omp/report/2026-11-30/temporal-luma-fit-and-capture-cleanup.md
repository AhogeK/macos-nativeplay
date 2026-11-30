# Temporal Luma Fit and Capture Cleanup

- Date: 2026-11-30
- Commit: `e5f0a8d` (`feat: add motion-adaptive luma fit and remove capture leftovers`)
- Parent/baseline: `6038de9`; rendering baseline `5064c39` remains unchanged in history
- Build: `build/PS5Stream.app`, build 48
- Scope: SDR `Clear 4K 3840×2160`

## 1. Objective

Add a motion-adaptive temporal denoiser and a two-band luma-only sharpener to `fitfrag`, remove the temporary frame-capture path, and disable the client-side video-profile auto-downgrade. No new full-screen Render Pass and no macOS display-mode change.

## 2. Code changes

### `Sources/RenderShaders/RenderShaderSource.swift`

`fitfrag` now:

- binds a history texture at texture index 1;
- reads the current 3×3 neighborhood;
- clamps history to the current neighborhood RGB envelope;
- computes motion weight from |Y(curr) − Y(prev)|:
  `alpha = 0.28 * (1 - smoothstep(0.008, 0.040, deltaY))`;
- uses `hasHistory == 0` to disable temporal blending;
- reuses the same 3×3 samples for:
  - fine detail: `Ybase - Ycross1.0`, weight `0.65`;
  - mid detail: `Ybase - Ydiag1.414`, weight `0.85`;
- scales the sharpening delta by `u.sharpness`;
- applies `smoothstep(0, 0.08, Y)` and `1 - smoothstep(0.92, 1, Y)` end protection;
- limits output to `[Ymin - 0.15*range, Ymax + 0.15*range]`;
- keeps HDR positive-sharpening attenuation;
- applies final triangular dither.

### `Sources/PS5Stream/Renderer.swift`

- Adds `historyTexture` and `historyValid`.
- Adds `historyTarget(width:height:)` with `.rgba16Float`, private storage.
- Resets history on `resetPipelineState()`.
- In `presentReady`:
  - binds history at texture index 1 when available;
  - sets `FitUniforms.hasHistory`;
  - after the fit render, blits the current ready slot into the history texture in the same command buffer.

The history is a private texture rather than the previous `ReadyTexturePool` slot. The 2-slot pool can recycle the previous slot before the next fit, so binding the prior slot directly would blend an overwritten texture. The blit adds no full-screen Render Pass, but it is an additional bandwidth operation and is documented as a deviation.

### `Sources/CPS5/ps5.c`

- `info.video_profile_auto_downgrade` changed from `true` to `false`, so the client does not permit the PS5 to downgrade the requested video profile.

### Capture cleanup

Removed:

- `Sources/PS5Stream/FrameCaptureRecorder.swift`
- `Tools/capture-sdr.command`
- `Tools/capture-hdr.command`
- `Tools/capture-motion.command`
- `--capture-*` options and startup wiring in `main.swift`
- `R` capture key and HUD capture row in `Renderer.swift` / `HUDView.swift`

The existing `V` / `--dump-frame` debugging path is unchanged.

## 3. Validation

```text
swift test: 27 tests, 0 failures
SDRDarkFloorTests: pass
ShaderCompileTests: pass
FramePlanningTests: pass
Tools/make-app.sh: build 48
git diff --check: clean
git status: clean
```

Real PS5 SDR `Clear 4K 3840×2160` log:

| Metric | Result |
|---|---:|
| GPU steady | 1.33–1.93 ms |
| GPU first/warm-up | 2.98 ms |
| P50 / P95 | 2–3 / 3–4 ms |
| FPS | 60 |
| RX during the static test | 0.2–2.5 Mbit/s |

The fast-camera pan visual check for ghosting, black edges and R★ was not completed in this run. The log gate passed; the visual gate remains open.

## 4. Complete diff

commit e5f0a8d36e3666a4d860b524fba5cc36c0ffc36c
Author:     AhogeK <ahogek@gmail.com>
AuthorDate: Mon Nov 30 18:11:47 2026 +0800
Commit:     AhogeK <ahogek@gmail.com>
CommitDate: Mon Nov 30 18:11:47 2026 +0800

    feat: add motion-adaptive luma fit and remove capture leftovers
    
    - Bind a private history texture and blend only low-motion pixels after neighborhood clamping.
    - Reuse the 3x3 samples for cross and diagonal luma unsharp, with 8% end protection.
    - Disable PS5 video-profile auto-downgrade so the requested bitrate is retained.
    - Remove the temporary frame-capture command, recorder and HUD hook.

 Sources/CPS5/ps5.c                             |   2 +-
 Sources/PS5Stream/FrameCaptureRecorder.swift   | 207 -------------------------
 Sources/PS5Stream/HUDView.swift                |   9 +-
 Sources/PS5Stream/Renderer.swift               |  51 +++++-
 Sources/PS5Stream/main.swift                   |  27 +---
 Sources/RenderShaders/RenderShaderSource.swift |  93 +++++------
 Tools/capture-hdr.command                      |  10 --
 Tools/capture-motion.command                   |   9 --
 Tools/capture-sdr.command                      |   9 --
 9 files changed, 100 insertions(+), 317 deletions(-)

~~~~diff
diff --git a/Sources/CPS5/ps5.c b/Sources/CPS5/ps5.c
index 777ccb3..0f6d6c0 100644
--- a/Sources/CPS5/ps5.c
+++ b/Sources/CPS5/ps5.c
@@ -262,7 +262,7 @@ PSSession *ps_session_start(const PSConfig *config)
 	info.video_profile.max_fps = config->fps;
 	info.video_profile.bitrate = config->bitrate_kbps;
 	info.video_profile.codec = config->hdr ? CHIAKI_CODEC_H265_HDR : CHIAKI_CODEC_H265;
-	info.video_profile_auto_downgrade = true;
+	info.video_profile_auto_downgrade = false;
 	info.enable_keyboard = true;
 	info.enable_dualsense = config->dualsense;
 	info.enable_idr_on_fec_failure = true;
diff --git a/Sources/PS5Stream/FrameCaptureRecorder.swift b/Sources/PS5Stream/FrameCaptureRecorder.swift
deleted file mode 100644
index a852e96..0000000
--- a/Sources/PS5Stream/FrameCaptureRecorder.swift
+++ /dev/null
@@ -1,207 +0,0 @@
-import CoreVideo
-import Foundation
-import QuartzCore
-
-/// Test-only capture of decoded frames, before colour conversion or tone mapping.
-///
-/// Each frame is written as a raw bi-planar `.yuv` file plus a `meta.json`. For 10-bit HDR the
-/// samples stay in their native little-endian 16-bit storage; nothing is converted, so the
-/// enhancement probe can compare the real PQ/Rec.2020 stream instead of a screen recording.
-final class FrameCaptureRecorder {
-    static let shared = FrameCaptureRecorder()
-
-    private let lock = NSLock()
-    private var directory: URL?
-    private var limit = 0
-    private var written = 0
-    private var failed = false
-    private var armed = false
-    private var delay: TimeInterval = 0
-    private var firstFrameAt: CFTimeInterval?
-    private var onComplete: (() -> Void)?
-    private var meta: [String: Any] = [:]
-    private var status = ""
-    private init() {}
-
-    var isActive: Bool {
-        lock.lock()
-        defer { lock.unlock() }
-        return directory != nil
-    }
-
-    func start(directory: URL, limit: Int, delay: TimeInterval = 0,
-               onComplete: (() -> Void)? = nil) {
-        guard limit > 0 else { return }
-        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
-        lock.lock()
-        self.directory = directory
-        self.limit = limit
-        self.delay = max(0, delay)
-        self.onComplete = onComplete
-        armed = false
-        firstFrameAt = nil
-        written = 0
-        failed = false
-        meta = [:]
-        status = self.delay > 0 ? "Capture: waiting \(Int(self.delay))s..." : "Capture: press R"
-        lock.unlock()
-        print("capture: will record \(limit) decoded frames after \(max(0, delay))s from first frame")
-    }
-
-    func trigger() {
-        lock.lock()
-        guard directory != nil, !armed, limit > 0, !failed else {
-            lock.unlock()
-            return
-        }
-        armed = true
-        status = "Capture: recording..."
-        lock.unlock()
-        print("capture: trigger received")
-    }
-
-    var statusText: String {
-        lock.lock()
-        defer { lock.unlock() }
-        return status
-    }
-
-    /// Called on the decoder thread. Copying a frame is synchronous, but the recorder lock is only
-    /// held while choosing the frame index; all file I/O happens outside it.
-    func capture(_ pixelBuffer: CVPixelBuffer) {
-        var logMessage: String?
-        lock.lock()
-        guard let directory, limit > 0, written < limit, !failed else {
-            lock.unlock()
-            return
-        }
-        if !armed {
-            if delay <= 0 {
-                lock.unlock()
-                return
-            }
-            let now = CACurrentMediaTime()
-            if firstFrameAt == nil {
-                firstFrameAt = now
-                logMessage = "capture: first frame seen; waiting \(delay)s"
-            }
-            guard let firstFrameAt, now - firstFrameAt >= delay else {
-                lock.unlock()
-                if let logMessage { print(logMessage) }
-                return
-            }
-            armed = true
-            status = "Capture: recording..."
-            logMessage = "capture: recording \(limit) frames now"
-        }
-        let index = written
-        written += 1
-        let shouldFinish = written == limit
-        lock.unlock()
-        if let logMessage { print(logMessage) }
-
-        do {
-            try write(pixelBuffer, index: index, to: directory)
-        } catch {
-            lock.lock()
-            failed = true
-            let path = directory.path
-            lock.unlock()
-            print("capture: failed at frame \(index): \(error); path \(path)")
-            return
-        }
-
-        if shouldFinish {
-            finish()
-        }
-    }
-
-    private func write(_ pixelBuffer: CVPixelBuffer, index: Int, to directory: URL) throws {
-        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
-        let bits = (pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
-                    pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange) ? 10 : 8
-        let planes = CVPixelBufferGetPlaneCount(pixelBuffer)
-        guard planes >= 2 else { throw CaptureError.unsupported("plane count \(planes)") }
-
-        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
-        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
-
-        var data = Data()
-        for plane in 0..<min(planes, 2) {
-            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane) else {
-                throw CaptureError.unsupported("plane \(plane) has no base address")
-            }
-            let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
-            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane)
-            let bytes = base.assumingMemoryBound(to: UInt8.self)
-            for row in 0..<height {
-                data.append(bytes.advanced(by: row * stride), count: stride)
-            }
-        }
-
-        let url = directory.appendingPathComponent(String(format: "frame-%03d.yuv", index))
-        try data.write(to: url, options: .atomic)
-
-        if index == 0 {
-            lock.lock()
-            meta = [
-                "width": CVPixelBufferGetWidth(pixelBuffer),
-                "height": CVPixelBufferGetHeight(pixelBuffer),
-                "pixelFormat": pixelFormat,
-                "bitsPerComponent": bits,
-                "planes": planes,
-                "bytesPerRowY": CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0),
-                "heightY": CVPixelBufferGetHeightOfPlane(pixelBuffer, 0),
-                "bytesPerRowC": CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1),
-                "heightC": CVPixelBufferGetHeightOfPlane(pixelBuffer, 1),
-                "matrix": attachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey) ?? "unknown",
-                "transfer": attachment(pixelBuffer, kCVImageBufferTransferFunctionKey) ?? "unknown",
-                "primaries": attachment(pixelBuffer, kCVImageBufferColorPrimariesKey) ?? "unknown",
-                "chromaLocation": attachment(pixelBuffer, kCVImageBufferChromaLocationTopFieldKey) ?? "unknown",
-            ]
-            lock.unlock()
-        }
-    }
-
-    private func finish() {
-        lock.lock()
-        guard let directory else {
-            lock.unlock()
-            return
-        }
-        meta["frames"] = written
-        meta["filePattern"] = "frame-%03d.yuv"
-        let frames = written
-        let metadata = meta
-        let completion = onComplete
-        status = "Capture: captured \(frames) frames"
-        written = 0
-        limit = 0
-        armed = false
-        firstFrameAt = nil
-        onComplete = nil
-        lock.unlock()
-
-        do {
-            let data = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
-            try data.write(to: directory.appendingPathComponent("meta.json"), options: .atomic)
-            print("capture: wrote \(metadata["frames"] ?? 0) frames to \(directory.path)")
-        } catch {
-            print("capture: metadata write failed: \(error)")
-        }
-        completion?()
-    }
-
-    private func attachment(_ pixelBuffer: CVPixelBuffer, _ key: CFString) -> String? {
-        CVBufferCopyAttachment(pixelBuffer, key, nil) as? String
-    }
-}
-
-private enum CaptureError: Error, CustomStringConvertible {
-    case unsupported(String)
-    var description: String {
-        switch self {
-        case .unsupported(let message): return message
-        }
-    }
-}
diff --git a/Sources/PS5Stream/HUDView.swift b/Sources/PS5Stream/HUDView.swift
index b92eb10..4501fa6 100644
--- a/Sources/PS5Stream/HUDView.swift
+++ b/Sources/PS5Stream/HUDView.swift
@@ -23,7 +23,6 @@ struct HUDMetrics {
     var latencyMode: String = "VSync"
     var hdr: Bool = false
     var upscale: String = "Off"
-    var capture: String = ""
 }
 
 final class HUDView: NSView {
@@ -36,7 +35,6 @@ final class HUDView: NSView {
     private let frameLine = NSTextField(labelWithString: "")
     private let upscaleLine = NSTextField(labelWithString: "")
     private let future = NSTextField(labelWithString: "")
-    private let captureLine = NSTextField(labelWithString: "")
     private let graph = FrameGraphView(frame: .zero)
 
     override init(frame: NSRect) {
@@ -46,7 +44,7 @@ final class HUDView: NSView {
         layer?.cornerRadius = 8
         layer?.masksToBounds = true
 
-        for label in [chip, stream, display, fps, detail, memory, frameLine, upscaleLine, future, captureLine] {
+        for label in [chip, stream, display, fps, detail, memory, frameLine, upscaleLine, future] {
             label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
             label.textColor = .white
             label.lineBreakMode = .byClipping
@@ -59,7 +57,6 @@ final class HUDView: NSView {
         future.textColor = NSColor(calibratedWhite: 0.55, alpha: 1)
         upscaleLine.textColor = .systemGreen
         upscaleLine.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
-        captureLine.textColor = NSColor.systemYellow
 
         let top = NSStackView(views: [chip, NSView(), stream])
         top.orientation = .horizontal
@@ -67,7 +64,7 @@ final class HUDView: NSView {
         let displayRow = NSStackView(views: [fps, NSView(), display])
         displayRow.orientation = .horizontal
         displayRow.spacing = 8
-        let stack = NSStackView(views: [top, displayRow, detail, memory, frameLine, upscaleLine, future, captureLine, graph])
+        let stack = NSStackView(views: [top, displayRow, detail, memory, frameLine, upscaleLine, future, graph])
         stack.orientation = .vertical
         stack.alignment = .leading
         stack.spacing = 4
@@ -108,8 +105,6 @@ final class HUDView: NSView {
         future.stringValue = metrics.latencyMode
         upscaleLine.stringValue = "Upscale  \(metrics.upscale)"
         graph.values = metrics.frameTimes
-        captureLine.stringValue = metrics.capture
-        captureLine.isHidden = metrics.capture.isEmpty
     }
 
     func apply(enabled: Bool, opacity: Double) {
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 1f0f0f1..22a55fd 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -73,11 +73,11 @@ private struct RcasUniforms {
 private struct FitUniforms {
     var sharpness: Float
     var hdr: Float
+    var hasHistory: UInt32
 }
 
 final class RenderView: NSView {
     var onKey: ((UInt16, Bool) -> Void)?
-    var onCapture: (() -> Void)?
     /// Smooth out banding and blocky gradients on the decoded planes (D toggles, remembered).
     private(set) var cleanup: Bool = {
         let d = UserDefaults.standard
@@ -181,6 +181,8 @@ final class RenderView: NSView {
     private let queueLimit = 3
     private var ready: [ReadyFrame] = []
     private let readyPool: ReadyTexturePool
+    private var historyTexture: MTLTexture?
+    private var historyValid = false
     private let preRenderWake = DispatchSemaphore(value: 0)
     private let presentWake = DispatchSemaphore(value: 0)
     private lazy var presentQueue = DispatchQueue(label: "ps5stream.present", qos: .userInteractive)
@@ -706,6 +708,8 @@ final class RenderView: NSView {
         pending.removeAll(keepingCapacity: true)
         lowLatencyPacer.reset()
         easuTexture = nil
+        historyTexture = nil
+        historyValid = false
         spatialScaler = nil
         spatialKey = ""
         lock.unlock()
@@ -992,7 +996,6 @@ final class RenderView: NSView {
         let cmd = event.modifierFlags.contains(.command)
         switch event.charactersIgnoringModifiers {
         case "d" where !cmd: setCleanup(!cleanup)
-        case "r" where !cmd: onCapture?()
         case "v" where !cmd: armFrameDump()
         case "s" where !cmd: onToggleSettings?()
         case "q" where cmd: NSApp.terminate(nil)
@@ -1005,7 +1008,6 @@ final class RenderView: NSView {
     /// Decoder thread: never blocks on Metal. Copies the picture into the pending queue.
     func submit(_ pixelBuffer: CVPixelBuffer, decodeAt: CFTimeInterval = CACurrentMediaTime(),
                 receivedAt: CFTimeInterval = 0) {
-        FrameCaptureRecorder.shared.capture(pixelBuffer)
         // Stage 0: one-shot decoded-plane dump, armed by V or --dump-frame.
         FrameDump.captureIfArmed(pixelBuffer)
         let trace = FrameTrace(receivedAt: receivedAt > 0 ? receivedAt : decodeAt,
@@ -1558,6 +1560,22 @@ final class RenderView: NSView {
                           view: (x: originX, y: originY, width: viewW, height: viewH), mode: mode)
     }
 
+    private func historyTarget(width: Int, height: Int) -> MTLTexture? {
+        lock.lock()
+        defer { lock.unlock() }
+        if let texture = historyTexture,
+           texture.width == width, texture.height == height {
+            return texture
+        }
+        let desc = MTLTextureDescriptor.texture2DDescriptor(
+            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
+        desc.usage = [.shaderRead, .shaderWrite]
+        desc.storageMode = .private
+        historyTexture = device.makeTexture(descriptor: desc)
+        historyValid = false
+        return historyTexture
+    }
+
     private func presentReady(_ ready: ReadyFrame, drawable: CAMetalDrawable) -> Bool {
         // An Off frame is already letterboxed into the drawable size captured at encode time.
         // If geometry changed while it waited, drop it rather than fitting the old bars into the
@@ -1603,18 +1621,41 @@ final class RenderView: NSView {
             znear: 0, zfar: 1))
         let exactCopy = viewW == ready.out.width && viewH == ready.out.height
         let hdrDrawable = drawable.texture.pixelFormat == .rgba16Float
+        let history = exactCopy ? nil : historyTarget(width: ready.out.width, height: ready.out.height)
+        var useHistory = false
+        if history != nil {
+            lock.lock()
+            useHistory = historyValid
+            lock.unlock()
+        }
         encoder.setRenderPipelineState(exactCopy
             ? (hdrDrawable ? copyPipelineHDR : copyPipeline)
             : (hdrDrawable ? fitPipelineHDR : fitPipeline))
         if !exactCopy {
             var fitUniforms = FitUniforms(
                 sharpness: ready.mode == .clear ? Float(sharpness) : 0,
-                hdr: hdrDrawable ? 1 : 0)
+                hdr: hdrDrawable ? 1 : 0,
+                hasHistory: useHistory ? 1 : 0)
             encoder.setFragmentBytes(&fitUniforms, length: MemoryLayout<FitUniforms>.stride, index: 0)
         }
         encoder.setFragmentTexture(ready.slot.texture, index: 0)
+        if !exactCopy {
+            encoder.setFragmentTexture(useHistory ? history : ready.slot.texture, index: 1)
+        }
         encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
         encoder.endEncoding()
+        if !exactCopy, let history {
+            let blit = cb.makeBlitCommandEncoder()
+            blit?.copy(from: ready.slot.texture, sourceSlice: 0, sourceLevel: 0,
+                       sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
+                       sourceSize: MTLSize(width: ready.out.width, height: ready.out.height, depth: 1),
+                       to: history, destinationSlice: 0, destinationLevel: 0,
+                       destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
+            blit?.endEncoding()
+            lock.lock()
+            historyValid = true
+            lock.unlock()
+        }
         let frame = ready.frame
         lock.lock()
         let targetHz = cachedMaxFPS
@@ -1831,7 +1872,7 @@ final class RenderView: NSView {
             latencyMode: modeName,
             hdr: hdr,
             upscale: upscaleName,
-            capture: FrameCaptureRecorder.shared.statusText)
+            )
         DispatchQueue.main.async { [weak self] in
             guard let self else { return }
             self.window?.title = line
diff --git a/Sources/PS5Stream/main.swift b/Sources/PS5Stream/main.swift
index f8f8d6b..71f442e 100644
--- a/Sources/PS5Stream/main.swift
+++ b/Sources/PS5Stream/main.swift
@@ -1,13 +1,11 @@
 // PS5Stream: native PS5 Remote Play for Apple silicon. The stream is a fixed 1080p60 SDR
 // transport, rendered natively into a 1920×1080 drawable and aspect-fit to the window.
 //
-//   PS5Stream --host 192.168.1.20 [--bitrate 100000] [--no-dualsense] [--windowed] [--screen builtin] [--on-quit ask|rest|keep] [--hud|--no-hud] [--hud-opacity 0.35] [--verbose] [--capture-frames DIR] [--capture-count 120]
+//   PS5Stream --host 192.168.1.20 [--bitrate 100000] [--no-dualsense] [--windowed] [--screen builtin] [--on-quit ask|rest|keep] [--hud|--no-hud] [--hud-opacity 0.35] [--verbose]
 //   PS5Stream --file clip.mov          (offline test of the render pipeline)
-//   --capture-frames writes that many decoded frames (raw bi-planar YCbCr + meta.json) before
-//   any colour conversion, so SDR/HDR probes can use the native stream instead of screen capture.
 //
 // Keys: D toggles artifact clean-up, V dumps the next decoded frame, M toggles the microphone,
-// R starts the armed 120-frame capture, S or Cmd-, shows settings, Cmd-Q quits, Cmd-Ctrl-F full screen.
+// S or Cmd-, shows settings, Cmd-Q quits, Cmd-Ctrl-F full screen.
 // Without a controller: arrows = d-pad, Return = cross, Esc = circle, P = PS, O = options, T = touchpad.
 
 import AVFoundation
@@ -45,10 +43,6 @@ struct Options {
     var builtinScreen = false
     var testOverlayScreen: Int?
     var dumpFrame = false
-    var captureFrames: String?
-    var captureCount = 120
-    var captureDelay: Double = 0
-    var captureExit = false
     var hudEnabled = (UserDefaults.standard.object(forKey: "hudEnabled") as? NSNumber)?.boolValue ?? true
     var hudOpacity = (UserDefaults.standard.object(forKey: "hudOpacity") as? NSNumber)?.doubleValue ?? 0.35
 
@@ -68,10 +62,6 @@ struct Options {
             case "--seconds": seconds = it.next().flatMap { Double($0) }
             case "--test-feedback": testFeedback = true
             case "--dump-frame": dumpFrame = true
-            case "--capture-frames": captureFrames = it.next()
-            case "--capture-count": captureCount = it.next().flatMap(Int.init) ?? captureCount
-            case "--capture-delay": captureDelay = it.next().flatMap(Double.init) ?? captureDelay
-            case "--capture-exit": captureExit = true
             case "--hdr": hdr = true
             case "--no-hdr": hdr = false
             case "--hdr-switch-after": hdrSwitchAfter = it.next().flatMap(Double.init)
@@ -172,19 +162,6 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
         view.setHUDEnabled(options.hudEnabled)
         view.setHUDOpacity(options.hudOpacity)
         if options.dumpFrame { view.armFrameDump() }
-        let exitAfterCapture = options.captureExit
-        if let path = options.captureFrames {
-            FrameCaptureRecorder.shared.start(directory: URL(fileURLWithPath: path),
-                                              limit: options.captureCount,
-                                              delay: options.captureDelay) {
-                if exitAfterCapture {
-                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { NSApp.terminate(nil) }
-                }
-            }
-        }
-        view.onCapture = {
-            FrameCaptureRecorder.shared.trigger()
-        }
         view.onMemoryPressure = { [weak self] in
             guard let self else { return }
             self.streaming = false
diff --git a/Sources/RenderShaders/RenderShaderSource.swift b/Sources/RenderShaders/RenderShaderSource.swift
index d863b7a..536de9e 100644
--- a/Sources/RenderShaders/RenderShaderSource.swift
+++ b/Sources/RenderShaders/RenderShaderSource.swift
@@ -10,7 +10,7 @@ static float finalDither(float2 pos) {
     return (n1 + n2) - 1.0;
 }
 struct Uniforms { float3x3 m; float3 offset; float4 chroma; float scale; };
-struct FitUniforms { float sharpness; float hdr; };
+struct FitUniforms { float sharpness; float hdr; uint hasHistory; };
 
 vertex VOut vmain(uint vid [[vertex_id]]) {
     float2 p = float2((vid << 1) & 2, vid & 2);
@@ -139,55 +139,60 @@ fragment float4 copyfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)
     outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
     return float4(outColor, 1.0);
 }
-fragment float4 fitfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]],
+fragment float4 fitfrag(VOut in [[stage_in]],
+                        texture2d<float> src [[texture(0)]],
+                        texture2d<float> history [[texture(1)]],
                         constant FitUniforms &u [[buffer(0)]]) {
     constexpr sampler s(filter::linear, address::clamp_to_edge);
-    float3 base = src.sample(s, in.uv).rgb;
+    const float3 lumaW = float3(0.2126, 0.7152, 0.0722);
     float2 size = float2(src.get_width(), src.get_height());
     float2 t = 1.0 / size;
-    float2 t2 = 2.0 / size;
-    const float3 lumaW = float3(0.2126, 0.7152, 0.0722);
-    float b = dot(src.sample(s, in.uv + float2(0.0, -t.y)).rgb, lumaW);
-    float d = dot(src.sample(s, in.uv + float2(-t.x, 0.0)).rgb, lumaW);
-    float e = dot(base, lumaW);
-    float f = dot(src.sample(s, in.uv + float2(t.x, 0.0)).rgb, lumaW);
-    float h = dot(src.sample(s, in.uv + float2(0.0, t.y)).rgb, lumaW);
 
-    float3 outColor = base;
-    if (u.sharpness > 0.001) {
-        float mn1 = min(min(b, d), min(f, h));
-        float mx1 = max(max(b, d), max(f, h));
-        float hitMin = min(mn1, e) / max(4.0 * mx1, 0.0001);
-        float denom = 4.0 * mn1 - 4.0;
-        float hitMax = abs(denom) > 0.0001 ? (1.0 - max(mx1, e)) / denom : 0.0;
-        float atten = exp2(-2.0 * (1.0 - clamp(u.sharpness, 0.0, 1.0)));
-        float lobe = max(-0.1875, min(max(-hitMin, hitMax), 0.0)) * atten;
-        float nz = 0.25 * b + 0.25 * d + 0.25 * f + 0.25 * h - e;
-        nz = clamp(abs(nz) / max(mx1 - mn1, 0.0001), 0.0, 1.0);
-        lobe *= (-0.5 * nz + 1.0);
-        float sharp = (lobe * (b + d + f + h) + e) / (4.0 * lobe + 1.0);
-        float delta = sharp - e;
-        float b2 = dot(src.sample(s, in.uv + float2(0.0, -t2.y)).rgb, lumaW);
-        float d2 = dot(src.sample(s, in.uv + float2(-t2.x, 0.0)).rgb, lumaW);
-        float f2 = dot(src.sample(s, in.uv + float2(t2.x, 0.0)).rgb, lumaW);
-        float h2 = dot(src.sample(s, in.uv + float2(0.0, t2.y)).rgb, lumaW);
-        float mn2 = min(min(b2, d2), min(f2, h2));
-        float mx2 = max(max(b2, d2), max(f2, h2));
-        float hitMin2 = min(mn2, e) / max(4.0 * mx2, 0.0001);
-        float denom2 = 4.0 * mn2 - 4.0;
-        float hitMax2 = abs(denom2) > 0.0001 ? (1.0 - max(mx2, e)) / denom2 : 0.0;
-        float lobe2 = max(-0.1875, min(max(-hitMin2, hitMax2), 0.0)) * atten;
-        float nz2 = 0.25 * b2 + 0.25 * d2 + 0.25 * f2 + 0.25 * h2 - e;
-        nz2 = clamp(abs(nz2) / max(mx2 - mn2, 0.0001), 0.0, 1.0);
-        lobe2 *= (-0.5 * nz2 + 1.0);
-        float sharp2 = (lobe2 * (b2 + d2 + f2 + h2) + e) / (4.0 * lobe2 + 1.0);
-        float delta2 = sharp2 - e;
-        delta += 0.25 * clamp(delta2, min(mn2, e) - e, max(mx2, e) - e);
-        float endGate = smoothstep(0.0, 0.08, e) * (1.0 - smoothstep(0.92, 1.0, e));
-        if (u.hdr > 0.5) { delta = delta > 0.0 ? delta * (1.0 - smoothstep(0.65, 0.80, e)) : delta; }
-        float outY = clamp(e + delta * endGate, min(mn1, e), max(mx1, e));
-        outColor = base + (outY - e);
+    float3 c00 = src.sample(s, in.uv + float2(-t.x, -t.y)).rgb;
+    float3 c10 = src.sample(s, in.uv + float2( 0.0, -t.y)).rgb;
+    float3 c20 = src.sample(s, in.uv + float2( t.x, -t.y)).rgb;
+    float3 c01 = src.sample(s, in.uv + float2(-t.x,  0.0)).rgb;
+    float3 curr = src.sample(s, in.uv).rgb;
+    float3 c21 = src.sample(s, in.uv + float2( t.x,  0.0)).rgb;
+    float3 c02 = src.sample(s, in.uv + float2(-t.x,  t.y)).rgb;
+    float3 c12 = src.sample(s, in.uv + float2( 0.0,  t.y)).rgb;
+    float3 c22 = src.sample(s, in.uv + float2( t.x,  t.y)).rgb;
+
+    float3 mn = min(min(min(c00, c10), min(c20, c01)),
+                    min(min(curr, c21), min(c02, min(c12, c22))));
+    float3 mx = max(max(max(c00, c10), max(c20, c01)),
+                    max(max(curr, c21), max(c02, max(c12, c22))));
+
+    // Motion-adaptive history: clamp first, then blend only where luma barely moves.
+    float3 prev = u.hasHistory != 0 ? history.sample(s, in.uv).rgb : curr;
+    float3 clamped = clamp(prev, mn, mx);
+    float yCurr = dot(curr, lumaW);
+    float yPrev = dot(prev, lumaW);
+    float alpha = 0.28 * (1.0 - smoothstep(0.008, 0.040, abs(yCurr - yPrev)));
+    if (u.hasHistory == 0) { alpha = 0.0; }
+    float3 base = mix(curr, clamped, alpha);
+
+    // Luma-only two-band unsharp from the same 3x3 samples.
+    float yBase = dot(base, lumaW);
+    float yCross = 0.25 * (dot(c10, lumaW) + dot(c01, lumaW) +
+                           dot(c21, lumaW) + dot(c12, lumaW));
+    float yDiag = 0.25 * (dot(c00, lumaW) + dot(c20, lumaW) +
+                          dot(c02, lumaW) + dot(c22, lumaW));
+    float hFine = yBase - yCross;
+    float hMid = yBase - yDiag;
+    float delta = (0.65 * hFine + 0.85 * hMid) * u.sharpness;
+    float y00 = dot(c00, lumaW), y10 = dot(c10, lumaW), y20 = dot(c20, lumaW);
+    float y01 = dot(c01, lumaW), y21 = dot(c21, lumaW);
+    float y02 = dot(c02, lumaW), y12 = dot(c12, lumaW), y22 = dot(c22, lumaW);
+    float yMin = min(min(min(y00, y10), min(y20, y01)), min(min(yCurr, y21), min(y02, min(y12, y22))));
+    float yMax = max(max(max(y00, y10), max(y20, y01)), max(max(yCurr, y21), max(y02, max(y12, y22))));
+    float range = max(yMax - yMin, 0.0001);
+    float endGate = smoothstep(0.0, 0.08, yBase) * (1.0 - smoothstep(0.92, 1.0, yBase));
+    if (u.hdr > 0.5 && delta > 0.0) {
+        delta *= 1.0 - smoothstep(0.65, 0.80, yBase);
     }
+    float yOut = clamp(yBase + delta * endGate, yMin - 0.15 * range, yMax + 0.15 * range);
+    float3 outColor = base + (yOut - yBase);
     outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
     return float4(outColor, 1.0);
 }
diff --git a/Tools/capture-hdr.command b/Tools/capture-hdr.command
deleted file mode 100755
index adef610..0000000
--- a/Tools/capture-hdr.command
+++ /dev/null
@@ -1,10 +0,0 @@
-#!/bin/bash
-set -euo pipefail
-cd "$(dirname "$0")/.."
-exec build/PS5Stream.app/Contents/MacOS/PS5Stream \
-  --host "${PS5_HOST:-192.168.5.224}" \
-  --hdr \
-  --capture-frames "$HOME/Movies/PS5Enhancement/hdr10" \
-  --capture-count 120 \
-  --capture-exit \
-  --seconds 120
diff --git a/Tools/capture-motion.command b/Tools/capture-motion.command
deleted file mode 100755
index 3475336..0000000
--- a/Tools/capture-motion.command
+++ /dev/null
@@ -1,9 +0,0 @@
-#!/bin/bash
-set -euo pipefail
-cd "$(dirname "$0")/.."
-exec build/PS5Stream.app/Contents/MacOS/PS5Stream \
-  --host "${PS5_HOST:-192.168.5.224}" \
-  --capture-frames "$HOME/Movies/PS5Enhancement/motion" \
-  --capture-count 120 \
-  --capture-exit \
-  --seconds 120
diff --git a/Tools/capture-sdr.command b/Tools/capture-sdr.command
deleted file mode 100755
index 3cc0a7a..0000000
--- a/Tools/capture-sdr.command
+++ /dev/null
@@ -1,9 +0,0 @@
-#!/bin/bash
-set -euo pipefail
-cd "$(dirname "$0")/.."
-exec build/PS5Stream.app/Contents/MacOS/PS5Stream \
-  --host "${PS5_HOST:-192.168.5.224}" \
-  --capture-frames "$HOME/Movies/PS5Enhancement/sdr" \
-  --capture-count 120 \
-  --capture-exit \
-  --seconds 120
~~~~

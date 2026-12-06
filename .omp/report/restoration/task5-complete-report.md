# Task 5 — Complete restoration report (2026-12-03)

## Scope and accepted decisions

- Scope: **1080p60 SDR source only**, Native output. HDR, output resolution changes, and 120 Hz
  frame generation are deferred to later rework and are not part of this gate.
- Option A accepted: the text gate is "strong-edge gradient >= Off", not ">= ground truth".
  No pre-scale sharpening is added in this change.
- `Classic` = 3×3 luma bilateral + grainless wide-tap deband. `strength=0` is exactly Off
  (0 ULP / 0.000 LSB). Legacy deband with grain stays offline-only.
- Budget: 3 consecutive whole-`preRender` frames over 16.7 ms lock restoration Off. The lock
  never auto-recovers; only a user mode change or stream reconnect resets it.
- Restoration is resolved only in `preRender`, which runs when a decoded source frame is popped.
  `displayLinkTick` only presents ready frames and never runs restoration.
- Frame-rate dips are upstream: `in` drops to 58 before rendering. They occur in both
  Low latency + Classic and VSync + Off; GPU stays below 1.3 ms. No renderer fix is proposed.

## Diff baseline

Base commit: `7010b19` (parent of the first restoration commit `2197e87`).
Diff target: working tree on `develop`, including committed restoration work and uncommitted
Task 3/4/5 changes. New untracked source/test files are included as new-file diffs.
Generated with:

```sh
git diff 7010b19 -- README.md Sources Tests
# plus git diff --no-index /dev/null for the three new source/test files
```

The full 1815-line diff is embedded in the appendix below and also saved as
`task5-code.diff` beside this report.

## Change inventory

| File | What changed and why |
|---|---|
| `README.md` | User-facing restoration naming, Off/Classic descriptions, CLI/keys, and known limits aligned with the current code. |
| `Sources/FramePlanning/RestorationMode.swift` | New typed mode: `off`, `classic`, hidden `neural`, offline `legacyClear`; `shaderValue` 0/1/2; `effective()` enforces SDR-only, unlocked budget, Classic-only live; `displayCases` exposes Off/Classic only. |
| `Sources/FramePlanning/SettingsMigration.swift` | `restorationMode(from:)` migrates the old `cleanup` boolean; invalid stored values fall back to Off without reusing the legacy alias. |
| `Sources/FramePlanning/RestorationBudgetPolicy.swift` | New pure state machine: active streak, 3-strike lock, finite-value guard, never auto-recovers, `reset()` for explicit re-enable. |
| `Sources/PS5Stream/Renderer.swift` | Extends `ClearUniforms`; replaces `cleanup` state with `restorationMode`; `setRestorationMode` resets budget/epoch; `D` toggles Off/Classic; `preRender` resolves effective mode, sends mode/strength, records epoch, and observes whole-command-buffer GPU time; completion handler locks degradation once. |
| `Sources/PS5Stream/SettingsPanel.swift` | Replaces Clean-up checkbox with Restoration popup; tracks `NSMenu` begin/end to avoid mutating an open popup; normalizes exactly one checkmark; defers `refresh()` until after menu close; removes observers in `deinit`. |
| `Sources/PS5Stream/main.swift` | CLI `--dump-sequence`; reset restoration budget at stream start, busy retry, and HDR reconnect; updates key/usage text. |
| `Sources/RenderShaders/ClearShaderSource.swift` | Uniform layout mirrors Swift; `chromaBicubic` blends to bilinear base with `eps=1e-4` when guide weights collapse (green-fringe fix); `debandRGB` takes `center` and `applyGrain`; new `restorationLuma` bilateral; `clearfrag` branches mode 1 (Classic) / mode 2 or legacy `cleanup` (offline) with `strength=0` identity. |
| `Sources/EnhancementProbe/main.swift` | Offline `--restore off|legacyClear|classic`, `--restore-strength`, `--repeat`; shared `encodeClear`; per-frame GPU median/min/max, half-bit ULP/LSB residual, PNG output, `restore-metrics.json`; `encodeClearLinear` keeps the existing EWA path neutral. |
| `Sources/PS5Stream/FrameDump.swift`, `FramePacketStats.swift`, `HEVCDecoder.swift` | Gate 0 frame dumping: side-by-side Cb/Cr PGMs, packet stats, delayed-IRAP handling; used to build the offline fixtures. |
| `Sources/FramePlanning/OutputResolution.swift` | Resolution contract touched by the Gate 0/mode work; output-resolution tests remain focused. |
| `Tests/FramePlanningTests/RestorationModeTests.swift` | Migration, shader mapping, public/display cases, and all `effective()` guard paths. |
| `Tests/FramePlanningTests/RestorationBudgetPolicyTests.swift` | Streak, 3-strike lock, equal-budget boundary, locked-never-recovers, reset. |
| `Tests/FramePlanningTests/ClearChromaRegressionTests.swift` | Real-Metal regression: constant chroma + white luma row stays magenta at 16×16 and 1920×1080, adjacent rows do not pick up white luma. |
| `Tests/FramePlanningTests/ShaderCompileTests.swift` | Asserts `clearfrag` exists and helper `restorationLuma` is not a fragment entry point. |
| `Tests/FramePlanningTests/FramePacketStatsTests.swift`, `OutputResolutionTests.swift` | Cover Gate 0 packet stats and unchanged resolution behavior. |

## Evidence and verification

| Check | Result |
|---|---|
| `swift build` | pass |
| Focused tests | 27 pass across RestorationMode, BudgetPolicy, ShaderCompile, ClearChroma, OutputResolution |
| Full suite | 121 XCTest + 17 Swift Testing pass |
| `.omp/tools/check-ai-boundary.sh` | 3 PASS |
| `git diff --check` | clean |
| Classic strength=0 | 0 ULP / 0.000 LSB on Gate 0 scenes |
| Offline PSNR/SSIM vs GT | Grainless deband frame 0 29.7263/0.970293 above Off 29.6976/0.968604 |
| Texture/temporal | Ad-hoc scene high-pass numbers withdrawn; 20-frame mad 0.209 remains offline evidence |
| GPU delta | <=0.724 ms on fixtures; offline 6-frame median +0.487 ms; live <1.3 ms |
| Live frame rate | 55–60 shown, 57–58 in motion; `in` = 58 at RX 35–41 Mbit/s in both modes |
| Settings popup | Off/Classic checkmark singular after menu close |

No commit or push has been made in this round. `develop` contains earlier restoration commits
`2197e87`, `7718ffb`, `7b03095`, `f19204b`, `c1370be`; Task 4/5 code and the report set are
uncommitted in the working tree.

## Open questions and options

1. **Crispness target.** GT top-1% gradient is ~247.8 while Off and Classic are ~188.4. Classic
   does not soften strong edges relative to Off, but it cannot add detail lost upstream.
   - A) Seal the current version, record "not native-sharp" as a known limitation.
   - B) Keep measuring the gap with existing GT/Off/Classic crops before deciding.
   - C) Open a new enhancement workstream that revisits pre-scale sharpening or super-resolution.
   Recommendation: A or B. C reverses the accepted Option A and introduces ringing risk.
2. **Sealing.** A commit needs an explicit authorization in the current turn. Nothing is staged.
3. **Residual banding.** If banding is still visible after Classic, the fallback is output-level
   ordered dithering after scaling/RCAS, not grain in the source pipeline. Decide only after the
   current build is sealed or a new visual comparison is run.
4. **`neural` enum case.** It is hidden and resolves to shader mode 0. Keep it as a Phase B
   placeholder, or remove it now and re-add in Phase B. No user-visible impact either way.
5. **Budget threshold.** 3 consecutive frames over 16.7 ms and permanent lock until reset are
   conservative. If real runs never lock, the threshold is harmless but untested in anger.

## Appendix — full code diff

```diff
diff --git a/README.md b/README.md
index b5e1f30..2745dab 100644
--- a/README.md
+++ b/README.md
@@ -34,7 +34,7 @@ Low latency and frame generation are intentionally not combinable. Frame generat
 - **Hardware decode.** VideoToolbox decodes 1080p60 HEVC from chiaki-ng: 8-bit `420v` for SDR, 10-bit `x420` PQ for HDR10.
 - **HDR through macOS.** PQ frames use `extendedLinearITUR_2020` and HDR10 EDR metadata. macOS owns tone mapping; the app does not apply a custom Rec.2020→sRGB rolloff.
 - **Clean output scaling.** The Clear shader converts YCbCr to RGB, then EWA Lanczos scales native 1080p into 1440p or 4K. RCAS sharpness is adjustable for non-native output.
-- **Artifact clean-up.** An edge-protected RGB-domain deband reduces SDR banding. It is on by default and disabled for 10-bit HDR.
+- **Restoration.** `Off` or `Classic`; Classic applies a luma-only 3×3 bilateral plus a grainless wide-tap deband that preserves strong edges and adds no pre-scale grain. It is off for new profiles, migrates old `cleanup=true` to Classic, and is bypassed for 10-bit HDR. Neural is hidden until Phase B.
 - **Real telemetry.** The HUD shows chip, source cadence, FPS, display Hz, GPU time, CPU, memory, frame time, Dec→Screen latency p50/p95, upscale label, HDR/SDR state, and frame-generation status. The window title and log add network rate, FEC, decode errors, callback timing, and queue fields.
 - **Offline research probe.** A separate `EnhancementProbe` executable experiments with FSRCNNX and temporal super-resolution. It is not part of the runtime app.
 
@@ -45,7 +45,7 @@ flowchart TD
     A[PS5 / local test clip] --> B[chiaki-ng transport<br/>FEC + input]
     B --> C[Bounded decode inbox<br/>keyframe-aware recovery]
     C --> D[VideoToolbox HEVC decode<br/>SDR 8-bit 420v<br/>HDR10 10-bit x420]
-    D --> E[Clear shader<br/>YCbCr → RGB · SDR clean-up]
+    D --> E[Clear shader<br/>YCbCr → RGB · SDR restoration]
     E --> F[EWA Lanczos scale<br/>Native / 1440p / 4K]
     F --> G[RCAS fit<br/>sRGB / HDR10 EDR]
     G --> H[Presentation mode<br/>VSync 60 · Low latency<br/>Frame generation 60→120]
@@ -109,7 +109,7 @@ Press **S** or **⌘,** to open settings.
 | Row | Control |
 |---|---|
 | **Stream** | Read-only source cadence readout |
-| **Clean-up** | Artifact clean-up checkbox |
+| **Restoration** | `Off` or `Classic`; Neural is hidden until Phase B |
 | **Mode** | `VSync 60`, `Low latency`, or `Frame generation 60→120` |
 | **Resolution** | `Native`, `1440p`, or `4K` |
 | **Sharpness** | RCAS sharpness, 0…1; hidden for `Native` |
@@ -118,14 +118,14 @@ Press **S** or **⌘,** to open settings.
 | **Controller** | DualSense vibration strength |
 | **Reset** | Restore defaults |
 
-Defaults: VSync, 4K output, sharpness 0.50, HUD on at 0.35 opacity, volume 1.0, vibration 0.2.
+Defaults: VSync, 4K output, sharpness 0.50, restoration off for new profiles, HUD on at 0.35 opacity, volume 1.0, vibration 0.2.
 
 ### Keyboard and controller
 
 | Key | Action |
 |---|---|
 | `S` / `⌘,` | Show or hide settings |
-| `D` | Toggle Artifact clean-up |
+| `D` | Toggle Restoration between `Off` and `Classic` |
 | `V` | Arm the next decoded frame dump |
 | `M` | Toggle microphone |
 | `⌃⌘F` | Toggle full screen |
@@ -151,6 +151,7 @@ Pass options with `open -a PS5Stream --args <options>`, or run the executable di
 | `--hud` / `--no-hud` | Start with the HUD on or off |
 | `--hud-opacity <0…1>` | Initial HUD opacity |
 | `--dump-frame` | Dump the first decoded frame |
+| `--dump-sequence <n>` | Capture `n` decoded frames plus `packets.jsonl` |
 | `--verbose` | Detailed chiaki and render logging |
 | `--test-feedback` | Controller self-test |
 | `--test-overlay` | Test overlay path |
@@ -168,7 +169,7 @@ The log is at `~/Library/Logs/PS5Stream.log`. It prints a stats line every secon
 | No paired console | Pair the PS5 in chiaki-ng first. |
 | Remote Play already in use | Close the other session; the app retries while the console releases it. |
 | Stutter or blocky picture | Use Ethernet or lower `--bitrate`; check `lost`, decode errors, and emit gap in the title. |
-| Dark gradients show steps | Confirm Artifact clean-up is on. The SDR source is 8-bit; HDR disables this clean-up. |
+| Dark gradients show steps | The 8-bit SDR source can band; Classic applies a grainless deband but does not add dither. HDR bypasses restoration. |
 | HDR looks wrong | Confirm the Mac display supports HDR and launch with `--hdr`. HDR tone mapping is handled by macOS. |
 | Frame generation unavailable | Use a ≥100 Hz display and select `Frame generation 60→120`; it is disabled in Low latency mode. |
 | Picture is letterboxed | Native 1080p and 16:9 content are aspect-fitted; non-16:9 windows show bars instead of stretching. |
@@ -213,7 +214,7 @@ swift test
 |---|---|
 | `Sources/PS5Stream` | Session, decode, renderer, HUD, settings, audio, input, and controller feedback |
 | `Sources/FramePlanning` | Stream modes, frame planning, HDR color, output resolution, and presentation policies |
-| `Sources/RenderShaders` | Clear shader, SDR clean-up, EWA Lanczos, RCAS, and HDR/SDR transfer |
+| `Sources/RenderShaders` | Clear shader, SDR restoration, EWA Lanczos, RCAS, and HDR/SDR transfer |
 | `Sources/CPS5` | chiaki-ng bridge |
 | `Sources/EnhancementProbe` | Offline super-resolution research executable; not part of the app |
 | `Tools` | Build, packaging, and offline experiment scripts |
@@ -223,7 +224,7 @@ swift test
 ## Known limits
 
 - The settings `Stream` row still reads `1080p60 · SDR` even during an HDR session.
-- Artifact clean-up is SDR-only. HDR relies on the 10-bit source and macOS EDR tone mapping.
+- Restoration is SDR-only. HDR relies on the 10-bit source and macOS EDR tone mapping; Neural is not available yet.
 - Frame generation is interpolation, not prediction. It adds fixed-cadence latency and requires a ≥100 Hz display.
 - Network and FEC counters are in the window title and log, not in the in-app HUD.
 - The offline neural upscaler is research tooling; the runtime path uses EWA Lanczos and RCAS only.
diff --git a/Sources/EnhancementProbe/main.swift b/Sources/EnhancementProbe/main.swift
index 3727bd3..cf18ad0 100644
--- a/Sources/EnhancementProbe/main.swift
+++ b/Sources/EnhancementProbe/main.swift
@@ -55,6 +55,8 @@ private struct ClearUniforms {
     var scale: Float
     var hdr: Float
     var cleanup: Float
+    var restorationMode: UInt32
+    var restorationStrength: Float
 }
 private struct ClearScaleUniforms {
     var hdr: Float
@@ -71,6 +73,40 @@ private struct FrameMetrics: Codable {
     let psnrVsCatmull: Double?
     let inputMaxNits: Double?
 }
+
+private enum RestoreMode: String, Equatable {
+    case off
+    case legacyClear
+    case classic
+
+    init?(cli: String) {
+        switch cli {
+        case "off": self = .off
+        case "legacyClear", "legacy": self = .legacyClear
+        case "classic": self = .classic
+        default: return nil
+        }
+    }
+
+    var cleanup: Float { self == .legacyClear ? 1 : 0 }
+    var shaderMode: UInt32 { self == .classic ? 1 : 0 }
+}
+
+private struct RestoreMetrics: Codable {
+    let frame: Int
+    let mode: String
+    let strength: Float
+    let gpuMsMedian: Double
+    let gpuMsMin: Double
+    let gpuMsMax: Double
+    let gpuMsRuns: [Double]
+    let deltaMs: Double
+    let gradient: Double
+    let psnrVsOff: Double?
+    let residualMaxULP: Int
+    let residualMaxLSB: Double
+    let residualChangedChannels: Int
+}
 private struct TemporalSample: Codable {
     let frame: Int
     let catmullDelta: Double
@@ -105,6 +141,9 @@ private final class Probe {
     let cnnPreset: String
     let temporal: Bool
     let rcasSharpness: Float
+    let restore: RestoreMode?
+    let restoreStrength: Float
+    let repeatCount: Int
     let isHDR: Bool
 
     let device: MTLDevice
@@ -132,7 +171,9 @@ private final class Probe {
     let uniforms: Uniforms
 
     init(input: URL, output: URL, scale: Float, limit: Int, stride: Int, pngEvery: Int,
-         useHDRLinear: Bool, strength: Float, cnnPreset: String, temporal: Bool, rcasSharpness: Float) throws {
+         useHDRLinear: Bool, strength: Float, cnnPreset: String, temporal: Bool,
+         rcasSharpness: Float, restore: RestoreMode?, restoreStrength: Float,
+         repeatCount: Int) throws {
         self.input = input
         self.output = output
         self.scale = scale
@@ -144,6 +185,9 @@ private final class Probe {
         self.cnnPreset = cnnPreset
         self.temporal = temporal
         self.rcasSharpness = rcasSharpness
+        self.restore = restore
+        self.restoreStrength = restoreStrength
+        self.repeatCount = max(1, repeatCount)
         let metaURL = input.appendingPathComponent("meta.json")
         guard let metaData = try? Data(contentsOf: metaURL) else {
             throw ProbeError.missing("missing \(metaURL.path)")
@@ -295,6 +339,10 @@ private final class Probe {
         let available = meta.frames
         let selected = (0..<min(limit, available)).map { $0 * stride }.filter { $0 < available }
         guard !selected.isEmpty else { throw ProbeError.unsupported("no frames selected") }
+        if let restore {
+            try runRestore(selected: selected, mode: restore)
+            return
+        }
         if temporal {
             try runTemporal(selected: selected)
             return
@@ -444,6 +492,117 @@ private final class Probe {
         print("probe: wrote \(output.path)/metrics.json")
     }
 
+    private struct ClearRun {
+        let ms: Double
+        let runs: [Double]
+        let pixels: [Float]
+        let bits: [UInt16]
+    }
+
+    private func runRestore(selected: [Int], mode: RestoreMode) throws {
+        guard !isHDR else {
+            throw ProbeError.unsupported("--restore is SDR-only; HDR keeps the existing path")
+        }
+        guard abs(scale - 1) < 0.001 else {
+            throw ProbeError.unsupported("--restore requires --scale 1, got \(scale)")
+        }
+        let strength = mode == .classic ? restoreStrength : 0
+        print("probe: restore \(mode.rawValue) strength \(strength) repeat \(repeatCount) on \(selected.count) frames")
+        var all: [RestoreMetrics] = []
+        for index in selected {
+            let frame = try loadFrame(index)
+            let (y, c) = try makeSourceTextures(frame)
+            let off = try runClearMode(y: y, c: c, mode: .off, strength: 0)
+            let selectedRun = mode == .off
+                ? off
+                : try runClearMode(y: y, c: c, mode: mode, strength: strength)
+            let offMetrics = measure(frame: index, arm: "restore-off", gpuMs: off.ms,
+                                     pixels: off.pixels)
+            let selectedMetrics = measure(frame: index, arm: "restore-\(mode.rawValue)",
+                                          gpuMs: selectedRun.ms, pixels: selectedRun.pixels,
+                                          reference: mode == .off ? nil : off.pixels)
+            let residual = mode == .off
+                ? (maxULP: 0, maxLSB: 0.0, changed: 0)
+                : compareHalf(off.bits, selectedRun.bits)
+            let tag = mode == .classic
+                ? String(format: "classic-s%.2f", strength)
+                : mode.rawValue
+            let metrics = RestoreMetrics(
+                frame: index, mode: mode.rawValue, strength: strength,
+                gpuMsMedian: selectedRun.ms,
+                gpuMsMin: selectedRun.runs.min() ?? selectedRun.ms,
+                gpuMsMax: selectedRun.runs.max() ?? selectedRun.ms,
+                gpuMsRuns: selectedRun.runs,
+                deltaMs: selectedRun.ms - off.ms,
+                gradient: selectedMetrics.gradient,
+                psnrVsOff: mode == .off ? nil : selectedMetrics.psnrVsCatmull,
+                residualMaxULP: residual.maxULP,
+                residualMaxLSB: residual.maxLSB,
+                residualChangedChannels: residual.changed)
+            all.append(metrics)
+            try writePNG(off.pixels, name: String(format: "frame-%03d-off.png", index))
+            if mode != .off {
+                try writePNG(selectedRun.pixels, name: String(format: "frame-%03d-\(tag).png", index))
+            }
+            print(String(format:
+                "frame %3d  off %6.3f ms  %@ %6.3f ms  delta %+6.3f ms  grad %.4f/%.4f  psnr %5.2f  residual %d ULP / %.3f LSB",
+                index, off.ms, tag, selectedRun.ms, selectedRun.ms - off.ms,
+                offMetrics.gradient, selectedMetrics.gradient,
+                selectedMetrics.psnrVsCatmull ?? 99, residual.maxULP, residual.maxLSB))
+        }
+        let data = try JSONEncoder().encode(all)
+        try data.write(to: output.appendingPathComponent("restore-metrics.json"), options: .atomic)
+        print("probe: wrote \(output.path)/restore-metrics.json")
+    }
+
+    private func runClearMode(y: MTLTexture, c: MTLTexture, mode: RestoreMode,
+                              strength: Float) throws -> ClearRun {
+        let out = try makeOutputTexture()
+        _ = try encodeClear(y: y, c: c, output: out, cleanup: mode.cleanup,
+                            restorationMode: mode.shaderMode, strength: strength)
+        var runs: [Double] = []
+        runs.reserveCapacity(repeatCount)
+        for _ in 0..<repeatCount {
+            runs.append(try encodeClear(y: y, c: c, output: out, cleanup: mode.cleanup,
+                                        restorationMode: mode.shaderMode, strength: strength))
+        }
+        let sorted = runs.sorted()
+        return ClearRun(ms: sorted[sorted.count / 2], runs: runs,
+                        pixels: readPixels(out), bits: readHalfBits(out))
+    }
+
+    private func readHalfBits(_ texture: MTLTexture) -> [UInt16] {
+        var raw = [UInt16](repeating: 0, count: outWidth * outHeight * 4)
+        raw.withUnsafeMutableBytes { bytes in
+            texture.getBytes(bytes.baseAddress!, bytesPerRow: outWidth * 8,
+                             from: MTLRegionMake2D(0, 0, outWidth, outHeight), mipmapLevel: 0)
+        }
+        return raw
+    }
+
+    private func compareHalf(_ a: [UInt16], _ b: [UInt16]) -> (maxULP: Int, maxLSB: Double, changed: Int) {
+        var maxULP = 0
+        var maxLSB = 0.0
+        var changed = 0
+        let count = min(a.count, b.count)
+        var i = 0
+        while i + 3 < count {
+            for channel in 0..<3 {
+                let x = a[i + channel]
+                let y = b[i + channel]
+                if x != y {
+                    changed += 1
+                    maxULP = max(maxULP, abs(Int(x) - Int(y)))
+                    let fx = Float(Float16(bitPattern: x))
+                    let fy = Float(Float16(bitPattern: y))
+                    maxLSB = max(maxLSB, Double(abs(fx - fy)) * 255.0)
+                }
+            }
+            i += 4
+        }
+        return (maxULP, maxLSB, changed)
+    }
+
     /// The legal HDR reference: peak nits in the un-scaled 1080p RGB conversion.
     private func sourceMaxNits(_ pixels: [Float], width: Int, height: Int) -> Double? {
         guard isHDR else { return nil }
@@ -680,9 +839,17 @@ private final class Probe {
     }
     private func encodeClearLinear(y: MTLTexture, c: MTLTexture) throws -> MTLTexture {
         let out = try makeOutputTexture()
+        _ = try encodeClear(y: y, c: c, output: out, cleanup: 0,
+                            restorationMode: 0, strength: 0)
+        return out
+    }
+
+    private func encodeClear(y: MTLTexture, c: MTLTexture, output: MTLTexture,
+                             cleanup: Float, restorationMode: UInt32,
+                             strength: Float) throws -> Double {
         let cb = queue.makeCommandBuffer()!
         let rp = MTLRenderPassDescriptor()
-        rp.colorAttachments[0].texture = out
+        rp.colorAttachments[0].texture = output
         rp.colorAttachments[0].loadAction = .clear
         rp.colorAttachments[0].storeAction = .store
         let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
@@ -691,14 +858,16 @@ private final class Probe {
         enc.setFragmentTexture(c, index: 1)
         var u = ClearUniforms(matrix: uniforms.matrix, offset: uniforms.offset,
                               chroma: uniforms.chroma, scale: uniforms.scale,
-                              hdr: 0, cleanup: 0)
+                              hdr: 0, cleanup: cleanup,
+                              restorationMode: restorationMode,
+                              restorationStrength: strength)
         enc.setFragmentBytes(&u, length: MemoryLayout<ClearUniforms>.stride, index: 0)
         enc.setFragmentBuffer(forwardLut, offset: 0, index: 1)
         enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
         enc.endEncoding()
         cb.commit()
         cb.waitUntilCompleted()
-        return out
+        return elapsed(cb)
     }
 
     private func encodeEWA(input: MTLTexture, output: MTLTexture, thin: Bool) throws -> Double {
@@ -908,7 +1077,7 @@ private final class Probe {
     }
 }
 
-private func parseArguments() -> (input: URL, output: URL, scale: Float, limit: Int, stride: Int, pngEvery: Int, hdrLinear: Bool, strength: Float, cnn: String, temporal: Bool, rcasSharpness: Float)? {
+private func parseArguments() -> (input: URL, output: URL, scale: Float, limit: Int, stride: Int, pngEvery: Int, hdrLinear: Bool, strength: Float, cnn: String, temporal: Bool, rcasSharpness: Float, restore: RestoreMode?, restoreStrength: Float, repeatCount: Int)? {
     var args = Array(CommandLine.arguments.dropFirst())
     var input: String?
     var output: String?
@@ -921,6 +1090,9 @@ private func parseArguments() -> (input: URL, output: URL, scale: Float, limit:
     var cnn = "hq"
     var temporal = false
     var rcasSharpness: Float = 0.7
+    var restore: RestoreMode?
+    var restoreStrength: Float = 1.0
+    var repeatCount = 5
     while !args.isEmpty {
         let key = args.removeFirst()
         switch key {
@@ -942,16 +1114,35 @@ private func parseArguments() -> (input: URL, output: URL, scale: Float, limit:
         case "--temporal": temporal = true
         case "--rcas-sharpness":
             if let v = args.first, let n = Float(v) { rcasSharpness = min(1, max(0, n)); args.removeFirst() }
+        case "--restore":
+            if let v = args.first {
+                guard let mode = RestoreMode(cli: v) else {
+                    fputs("probe: invalid --restore \(v); use off|legacyClear|classic\n", stderr)
+                    return nil
+                }
+                restore = mode
+                args.removeFirst()
+            }
+        case "--restore-strength":
+            if let v = args.first, let n = Float(v) {
+                restoreStrength = min(1, max(0, n))
+                args.removeFirst()
+            }
+        case "--repeat":
+            if let v = args.first, let n = Int(v) { repeatCount = max(1, n); args.removeFirst() }
         default: break
         }
     }
     guard let input, let output else { return nil }
-    return (URL(fileURLWithPath: input), URL(fileURLWithPath: output), scale, limit, max(1, stride), pngEvery, hdrLinear, strength, cnn, temporal, rcasSharpness)
+    return (URL(fileURLWithPath: input), URL(fileURLWithPath: output), scale, limit,
+            max(1, stride), pngEvery, hdrLinear, strength, cnn, temporal, rcasSharpness,
+            restore, restoreStrength, repeatCount)
 }
 
-let parsed = parseArguments()
+private let parsed = parseArguments()
 guard let parsed else {
     print("usage: EnhancementProbe --input DIR --output DIR [--scale 2.0] [--limit 12] [--stride 10]")
+    print("       EnhancementProbe --input DIR --output DIR --scale 1 --restore off|legacyClear|classic [--restore-strength 1.0] [--repeat 5]")
     exit(2)
 }
 do {
@@ -959,7 +1150,8 @@ do {
                           limit: parsed.limit, stride: parsed.stride, pngEvery: parsed.pngEvery,
                           useHDRLinear: parsed.hdrLinear, strength: parsed.strength,
                           cnnPreset: parsed.cnn, temporal: parsed.temporal,
-                          rcasSharpness: parsed.rcasSharpness)
+                          rcasSharpness: parsed.rcasSharpness, restore: parsed.restore,
+                          restoreStrength: parsed.restoreStrength, repeatCount: parsed.repeatCount)
     try probe.run()
 } catch {
     fputs("probe: \(error)\n", stderr)
diff --git a/Sources/FramePlanning/FramePacketStats.swift b/Sources/FramePlanning/FramePacketStats.swift
new file mode 100644
index 0000000..0fe9434
--- /dev/null
+++ b/Sources/FramePlanning/FramePacketStats.swift
@@ -0,0 +1,30 @@
+import Foundation
+
+/// Per-packet metadata captured before VideoToolbox consumes the access unit.
+/// The decoder does not expose PTS, so `receivedAt` is a receipt timestamp, not a
+/// presentation timestamp.
+public struct FramePacketStats: Equatable, Sendable {
+    public let bytes: Int
+    public let isIRAP: Bool
+    public let isIDR: Bool
+    public let receivedAt: Double
+    public let nalTypes: [UInt8]
+
+    public init(bytes: Int, isIRAP: Bool, isIDR: Bool, receivedAt: Double,
+                nalTypes: [UInt8]) {
+        self.bytes = bytes
+        self.isIRAP = isIRAP
+        self.isIDR = isIDR
+        self.receivedAt = receivedAt
+        self.nalTypes = nalTypes
+    }
+
+    public static func classify(nalTypes: [UInt8], bytes: Int,
+                                receivedAt: Double) -> FramePacketStats {
+        let isIRAP = nalTypes.contains { (16...21).contains(Int($0)) }
+        let isIDR = nalTypes.contains { $0 == 19 || $0 == 20 }
+        return FramePacketStats(
+            bytes: bytes, isIRAP: isIRAP, isIDR: isIDR,
+            receivedAt: receivedAt, nalTypes: nalTypes)
+    }
+}
diff --git a/Sources/FramePlanning/OutputResolution.swift b/Sources/FramePlanning/OutputResolution.swift
index 2a759dc..db1b770 100644
--- a/Sources/FramePlanning/OutputResolution.swift
+++ b/Sources/FramePlanning/OutputResolution.swift
@@ -23,7 +23,7 @@ public enum OutputResolution: String, CaseIterable {
 }
 
 public enum SettingsDefaults {
-    public static let cleanup = true
+    public static let restorationMode: RestorationMode = .off
     public static let lowLatency = false
     public static let frameGeneration = false
     public static let streamMode: StreamMode = .vsync
@@ -37,6 +37,7 @@ public enum SettingsDefaults {
     public static let productKeys: [String] = [
         "cleanup",
         "lowLatency",
+        "restorationMode",
         "frameGeneration",
         "outputResolution",
         "upscaleSharpness",
diff --git a/Sources/FramePlanning/RestorationMode.swift b/Sources/FramePlanning/RestorationMode.swift
new file mode 100644
index 0000000..f867e84
--- /dev/null
+++ b/Sources/FramePlanning/RestorationMode.swift
@@ -0,0 +1,42 @@
+import Foundation
+
+/// Product restoration modes. `legacyClear` is an offline comparison mode and is never
+/// exposed by the public control.
+public enum RestorationMode: String, CaseIterable, Sendable {
+    case off
+    case classic
+    case neural
+    case legacyClear
+
+    /// Phase A exposes only Off and Classic.
+    public static let publicCases: [RestorationMode] = [.off, .classic]
+
+    /// Phase A exposes only Off and Classic; Neural is hidden until Phase B exists.
+    public static let displayCases: [RestorationMode] = [.off, .classic]
+
+    /// Shader contract: 0 off, 1 classic, 2 legacyClear. Neural is not wired and resolves off.
+    public var shaderValue: UInt32 {
+        switch self {
+        case .off: return 0
+        case .classic: return 1
+        case .neural: return 0
+        case .legacyClear: return 2
+        }
+    }
+
+    /// Live contract: only Classic is eligible, SDR only, and a budget lock forces Off.
+    public static func effective(_ requested: RestorationMode, isTenBit: Bool,
+                                 budgetLocked: Bool) -> RestorationMode {
+        guard !isTenBit, !budgetLocked, requested == .classic else { return .off }
+        return .classic
+    }
+
+    public var label: String {
+        switch self {
+        case .off: return "Off"
+        case .classic: return "Classic"
+        case .neural: return "Neural"
+        case .legacyClear: return "Legacy clear"
+        }
+    }
+}
diff --git a/Sources/FramePlanning/SettingsMigration.swift b/Sources/FramePlanning/SettingsMigration.swift
index b3da7a0..2adece7 100644
--- a/Sources/FramePlanning/SettingsMigration.swift
+++ b/Sources/FramePlanning/SettingsMigration.swift
@@ -43,6 +43,20 @@ public enum SettingsMigration {
                    frameGeneration: boolValue(values["frameGeneration"]))
     }
 
+    public static func restorationMode(from values: [String: Any]) -> RestorationMode {
+        if values.keys.contains("restorationMode") {
+            guard let raw = values["restorationMode"] as? String,
+                  let stored = RestorationMode(rawValue: raw),
+                  RestorationMode.publicCases.contains(stored)
+            else { return .off }
+            return stored
+        }
+        if values.keys.contains("cleanup") {
+            return boolValue(values["cleanup"]) ? .classic : .off
+        }
+        return .off
+    }
+
     private static func boolValue(_ value: Any?) -> Bool {
         if let value = value as? Bool { return value }
         if let number = value as? NSNumber { return number.boolValue }
diff --git a/Sources/PS5Stream/FrameDump.swift b/Sources/PS5Stream/FrameDump.swift
index c4a81ca..2b830ac 100644
--- a/Sources/PS5Stream/FrameDump.swift
+++ b/Sources/PS5Stream/FrameDump.swift
@@ -1,19 +1,28 @@
-// One-shot diagnostic dump of a decoded frame. Stage 0 of the colour investigation: it answers
-// "does the decoded source already contain the banding?" before any renderer change.
+// Diagnostic dumps of decoded frames. The one-shot path answers "does the source
+// already contain the banding?"; the sequence path records a short, continuous
+// Gate 0 sample and its packet metadata.
 //
-// Writes into /tmp/ps5stream-dump-<timestamp>/:
+// One-shot writes into /tmp/ps5stream-dump-<timestamp>/:
 //   d0-attachments.txt  every CVBuffer attachment + format, plane geometry and Y min/max
 //   d1-y.pgm            full luma plane, as decoded
 //   d1-y-boost.pgm      luma with the dark end stretched 8x, so 1-code steps are visible
 //   d1-rows.csv         Y/Cb/Cr along the 25 %, 50 % and 75 % rows
 //   d1-cbcr.pgm         Cb and Cr planes side by side
+// Sequence writes frame-NNN-y.pgm, frame-NNN-cbcr.pgm and packets.jsonl.
 
 import CoreVideo
 import Foundation
+import FramePlanning
 
 enum FrameDump {
     private static var armed = false
+    private static var sequenceRemaining = 0
+    private static var sequenceIndex = 0
+    private static var sequenceDirectory: URL?
+    private static var latestPacketStats: FramePacketStats?
     private static let lock = NSLock()
+    private static let captureQueue = DispatchQueue(
+        label: "PS5Stream.FrameDump", qos: .utility)
 
     static func arm() {
         lock.lock()
@@ -22,37 +31,91 @@ enum FrameDump {
         print("dump: armed; the next decoded frame will be written to /tmp/ps5stream-dump-*")
     }
 
-    /// Captures and disarms. Returns true when a dump was written.
+    static func armSequence(count: Int) {
+        let bounded = min(max(count, 1), 300)
+        let dir = TempArtifacts.newDumpDirectory()
+        lock.lock()
+        sequenceRemaining = bounded
+        sequenceIndex = 1
+        sequenceDirectory = dir
+        latestPacketStats = nil
+        lock.unlock()
+        let readme = """
+        PS5Stream Gate 0 sequence capture
+        requested frames: \(bounded)
+        path: \(dir.path)
+        started: \(Date())
+        files: frame-NNN-y.pgm, frame-NNN-cbcr.pgm, packets.jsonl
+        """
+        try? readme.write(to: dir.appendingPathComponent("README.txt"),
+                          atomically: true, encoding: .utf8)
+        print("dump: armed sequence \(bounded); writing \(dir.path)")
+    }
+
+    static func notePacketStats(_ stats: FramePacketStats) {
+        lock.lock()
+        latestPacketStats = stats
+        lock.unlock()
+    }
+
+    /// Captures and disarms the one-shot, or advances the sequence. Returns true when written.
     @discardableResult
     static func captureIfArmed(_ pb: CVPixelBuffer) -> Bool {
         lock.lock()
-        let take = armed
-        armed = false
+        if armed {
+            armed = false
+            lock.unlock()
+            let dir = TempArtifacts.newDumpDirectory()
+            capture(pb, directory: dir, prefix: "d1", diagnostics: true)
+            return true
+        }
+        guard let dir = sequenceDirectory, sequenceRemaining > 0 else {
+            lock.unlock()
+            return false
+        }
+        let index = sequenceIndex
+        sequenceIndex += 1
+        sequenceRemaining -= 1
+        let stats = latestPacketStats
+        latestPacketStats = nil
+        let finished = sequenceRemaining == 0
+        if finished {
+            sequenceDirectory = nil
+        }
         lock.unlock()
-        guard take else { return false }
-        capture(pb)
+
+        captureQueue.async {
+            capture(pb, directory: dir, prefix: String(format: "frame-%03d", index),
+                    diagnostics: false)
+            appendPacket(index: index, stats: stats, to: dir)
+            if finished {
+                print("dump: sequence complete; wrote \(index) frames to \(dir.path)")
+            }
+        }
         return true
     }
 
-    private static func capture(_ pb: CVPixelBuffer) {
-        let dir = TempArtifacts.newDumpDirectory()
-
+    private static func capture(_ pb: CVPixelBuffer, directory: URL, prefix: String,
+                                diagnostics: Bool) {
         let format = CVPixelBufferGetPixelFormatType(pb)
         let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
+        let attachmentName = prefix == "d1" ? "d0-attachments.txt" : "\(prefix)-attachments.txt"
         var info = """
         pixel format: \(fourCC(format))
         dimensions: \(w)x\(h)
         planes: \(CVPixelBufferGetPlaneCount(pb))
         attachments:
         """
-        if let attachments = CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any] {
-            for key in attachments.keys.sorted() {
-                info += "\n  \(key) = \(attachments[key]!)"
+        if diagnostics {
+            if let attachments = CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any] {
+                for key in attachments.keys.sorted() {
+                    info += "\n  \(key) = \(attachments[key]!)"
+                }
             }
-        }
-        if let attachments = CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any] {
-            for key in attachments.keys.sorted() {
-                info += "\n  (not propagated) \(key) = \(attachments[key]!)"
+            if let attachments = CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any] {
+                for key in attachments.keys.sorted() {
+                    info += "\n  (not propagated) \(key) = \(attachments[key]!)"
+                }
             }
         }
 
@@ -60,9 +123,11 @@ enum FrameDump {
         defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
 
         guard CVPixelBufferIsPlanar(pb), CVPixelBufferGetPlaneCount(pb) >= 2 else {
-            try? info.write(to: dir.appendingPathComponent("d0-attachments.txt"),
-                            atomically: true, encoding: .utf8)
-            print("dump: wrote \(dir.path) (non-planar \(fourCC(format)); no Y/Cb/Cr planes)")
+            if diagnostics {
+                try? info.write(to: directory.appendingPathComponent(attachmentName),
+                                atomically: true, encoding: .utf8)
+            }
+            print("dump: wrote \(directory.path) (non-planar \(fourCC(format)); no Y/Cb/Cr planes)")
             return
         }
 
@@ -91,18 +156,21 @@ enum FrameDump {
                     maxY = max(maxY, v)
                 }
             }
-            info += "\nplane 0: \(pw)x\(ph) stride \(stride), Y min \(minY) max \(maxY)"
-            writePGM(dir.appendingPathComponent("d1-y.pgm"), pixels: luma, width: pw, height: ph,
-                     maxValue: maxCode)
-            // Stretch the darkest 32 codes of the video range so one-code steps become visible.
-            let boosted = luma.map { v -> UInt16 in
-                let d = Int(v) - (isTenBit ? 64 : 16)
-                return UInt16(max(0, min(maxCode, d * 8)))
+            if diagnostics {
+                info += "\nplane 0: \(pw)x\(ph) stride \(stride), Y min \(minY) max \(maxY)"
             }
-            writePGM(dir.appendingPathComponent("d1-y-boost.pgm"), pixels: boosted,
+            writePGM(directory.appendingPathComponent("\(prefix)-y.pgm"), pixels: luma,
                      width: pw, height: ph, maxValue: maxCode)
-            writeRows(dir.appendingPathComponent("d1-rows.csv"), luma: luma, lumaWidth: pw,
-                      lumaHeight: ph, pb: pb, isTenBit: isTenBit)
+            if diagnostics {
+                let boosted = luma.map { v -> UInt16 in
+                    let d = Int(v) - (isTenBit ? 64 : 16)
+                    return UInt16(max(0, min(maxCode, d * 8)))
+                }
+                writePGM(directory.appendingPathComponent("\(prefix)-y-boost.pgm"), pixels: boosted,
+                         width: pw, height: ph, maxValue: maxCode)
+                writeRows(directory.appendingPathComponent("\(prefix)-rows.csv"), luma: luma,
+                          lumaWidth: pw, lumaHeight: ph, pb: pb, isTenBit: isTenBit)
+            }
         }
 
         // Plane 1: interleaved Cb/Cr, written side by side.
@@ -129,14 +197,41 @@ enum FrameDump {
                     pixels[y * cw * 2 + cw + x] = UInt16(vcr)
                 }
             }
-            info += "\nplane 1: \(cw)x\(ch) interleaved CbCr, stride \(stride)"
-            writePGM(dir.appendingPathComponent("d1-cbcr.pgm"), pixels: pixels,
+            if diagnostics {
+                info += "\nplane 1: \(cw)x\(ch) interleaved CbCr, stride \(stride)"
+            }
+            writePGM(directory.appendingPathComponent("\(prefix)-cbcr.pgm"), pixels: pixels,
                      width: cw * 2, height: ch, maxValue: maxCode)
         }
 
-        try? info.write(to: dir.appendingPathComponent("d0-attachments.txt"),
-                        atomically: true, encoding: .utf8)
-        print("dump: wrote \(dir.path) (pixel format \(fourCC(format)), \(w)x\(h))")
+        if diagnostics {
+            try? info.write(to: directory.appendingPathComponent(attachmentName),
+                            atomically: true, encoding: .utf8)
+        }
+        print("dump: wrote \(directory.path) (\(prefix), \(fourCC(format)), \(w)x\(h))")
+    }
+
+    private static func appendPacket(index: Int, stats: FramePacketStats?, to directory: URL) {
+        var record: [String: Any] = ["frameIndex": index]
+        if let stats {
+            record["receivedAt"] = stats.receivedAt
+            record["bytes"] = stats.bytes
+            record["nalTypes"] = stats.nalTypes.map(Int.init)
+            record["isIRAP"] = stats.isIRAP
+            record["isIDR"] = stats.isIDR
+        }
+        guard JSONSerialization.isValidJSONObject(record),
+              let data = try? JSONSerialization.data(withJSONObject: record) else { return }
+        var line = data
+        line.append(0x0A)
+        let url = directory.appendingPathComponent("packets.jsonl")
+        if !FileManager.default.fileExists(atPath: url.path) {
+            FileManager.default.createFile(atPath: url.path, contents: nil)
+        }
+        guard let handle = try? FileHandle(forWritingTo: url) else { return }
+        defer { try? handle.close() }
+        _ = try? handle.seekToEnd()
+        try? handle.write(contentsOf: line)
     }
 
     private static func writePGM(_ url: URL, pixels: [UInt16], width: Int, height: Int,
diff --git a/Sources/PS5Stream/HEVCDecoder.swift b/Sources/PS5Stream/HEVCDecoder.swift
index c4df973..9c0f126 100644
--- a/Sources/PS5Stream/HEVCDecoder.swift
+++ b/Sources/PS5Stream/HEVCDecoder.swift
@@ -10,6 +10,7 @@ final class HEVCDecoder {
     var onNeedsKeyframe: (() -> Void)?
     var hdrEnabled = false
     var onFrame: ((CVPixelBuffer, CFTimeInterval, CFTimeInterval) -> Void)?
+    var onPacketStats: ((FramePacketStats) -> Void)?
     private(set) var lastDecodeMs = 0.0
     private(set) var samplesIn = 0
     private(set) var framesOut = 0
@@ -102,9 +103,10 @@ final class HEVCDecoder {
     func decode(_ buf: UnsafeBufferPointer<UInt8>, receivedAt: CFTimeInterval = 0) -> Bool {
         var sample = Data()
         var paramsChanged = false
-        var hasIRAP = false
+        var nalTypes: [UInt8] = []
         for nal in nalUnits(buf) {
             let type = (nal[0] >> 1) & 0x3f
+            nalTypes.append(type)
             switch type {
             case 32, 33, 34:
                 let d = Data(nal)
@@ -112,7 +114,6 @@ final class HEVCDecoder {
                 if type == 33, sps != d { sps = d; paramsChanged = true }
                 if type == 34, pps != d { pps = d; paramsChanged = true }
             case 0..<32:  // picture data
-                if (16...21).contains(type) { hasIRAP = true }
                 var len = UInt32(nal.count).bigEndian
                 withUnsafeBytes(of: &len) { sample.append(contentsOf: $0) }
                 sample.append(nal)
@@ -120,7 +121,10 @@ final class HEVCDecoder {
                 break  // AUD, SEI etc.
             }
         }
-        if recovery.awaitingKeyframe && !hasIRAP {
+        let stats = FramePacketStats.classify(
+            nalTypes: nalTypes, bytes: buf.count, receivedAt: Double(receivedAt))
+        onPacketStats?(stats)
+        if recovery.awaitingKeyframe && !stats.isIRAP {
             if paramsChanged || session == nil { _ = rebuildSession() }
             return false
         }
diff --git a/Sources/PS5Stream/Renderer.swift b/Sources/PS5Stream/Renderer.swift
index 4341c20..e573ee9 100644
--- a/Sources/PS5Stream/Renderer.swift
+++ b/Sources/PS5Stream/Renderer.swift
@@ -29,6 +29,8 @@ private struct ClearUniforms {
     var scale: Float
     var hdr: Float
     var cleanup: Float
+    var restorationMode: UInt32
+    var restorationStrength: Float
 }
 private struct ClearScaleUniforms {
     var hdr: Float
@@ -43,16 +45,11 @@ private struct FitUniforms {
 
 final class RenderView: NSView {
     var onKey: ((UInt16, Bool) -> Void)?
-    /// Smooth out banding and blocky gradients on the decoded planes (D toggles, remembered).
-    private(set) var cleanup: Bool = {
-        let d = UserDefaults.standard
-        if d.bool(forKey: "stage2DebandV1") {
-            return d.object(forKey: "cleanup") as? Bool ?? true
-        }
-        d.set(true, forKey: "cleanup")
-        d.set(true, forKey: "stage2DebandV1")
-        return true
+    /// SDR restoration selection. `cleanup` reports whether an SDR clean-up pass runs.
+    private(set) var restorationMode: RestorationMode = {
+        SettingsMigration.restorationMode(from: UserDefaults.standard.dictionaryRepresentation())
     }()
+    var cleanup: Bool { restorationMode != .off }
     private let device = MTLCreateSystemDefaultDevice()!
     private lazy var jincLut: MTLBuffer = Self.makeJincLut(device)
     private lazy var sdrTransferLut = Self.makeTransferLut(device, hdr: false)
@@ -218,6 +215,12 @@ final class RenderView: NSView {
     /// Beats the drain rule lets past the presentation gate.
     private var nativeDrainBeats = 0
     private let frameInterpolator = FrameInterpolator()
+
+    /// Whole-frame budget state; a lock persists until a mode change or stream reconnect.
+    private var restorationBudget = RestorationBudgetPolicy.State()
+    private var restorationEpoch = 0
+    /// Source frames arrive at 60 Hz. Only the pre-render queue observes this budget.
+    private static let restorationFrameBudgetMs = 1000.0 / 60.0
     private var memoryGuardTripped = false
 
     /// Bounded rings keep a long run flat in memory; capacity covers about a minute at 60 fps.
@@ -251,13 +254,27 @@ final class RenderView: NSView {
         onHUDConfigChanged?()
     }
 
-    func setCleanup(_ on: Bool) {
-        cleanup = on
-        UserDefaults.standard.set(on, forKey: "cleanup")
-        print("render: artifact clean-up \(on ? "on" : "off")")
+    func setRestorationMode(_ mode: RestorationMode) {
+        let supported = RestorationMode.publicCases.contains(mode) ? mode : .off
+        lock.lock()
+        restorationMode = supported
+        restorationBudget = RestorationBudgetPolicy.reset()
+        restorationEpoch += 1
+        lock.unlock()
+        UserDefaults.standard.set(supported.rawValue, forKey: "restorationMode")
+        UserDefaults.standard.set(supported != .off, forKey: "cleanup")
+        print("render: restoration \(supported.label)")
         onSettingsChanged?()
     }
 
+    /// Fresh budget for a new stream session; user mode changes reset it too.
+    func resetRestorationBudget() {
+        lock.lock()
+        restorationBudget = RestorationBudgetPolicy.reset()
+        restorationEpoch += 1
+        lock.unlock()
+    }
+
 
     /// Stage 0 diagnostic: dump the next decoded frame's planes and colour attachments.
     func armFrameDump() { FrameDump.arm() }
@@ -676,7 +693,7 @@ final class RenderView: NSView {
     }
 
     func resetSettings() {
-        setCleanup(SettingsDefaults.cleanup)
+        setRestorationMode(SettingsDefaults.restorationMode)
         setStreamMode(SettingsDefaults.streamMode)
         setOutputResolution(SettingsDefaults.outputResolution)
         setSharpness(SettingsDefaults.sharpness)
@@ -1040,7 +1057,7 @@ final class RenderView: NSView {
         if event.isARepeat { return }
         let cmd = event.modifierFlags.contains(.command)
         switch event.charactersIgnoringModifiers {
-        case "d" where !cmd: setCleanup(!cleanup)
+        case "d" where !cmd: setRestorationMode(cleanup ? .off : .classic)
         case "v" where !cmd: armFrameDump()
         case "s" where !cmd: onToggleSettings?()
         case "q" where cmd: NSApp.terminate(nil)
@@ -1293,7 +1310,8 @@ final class RenderView: NSView {
                                chroma: simd_float4(chromaShift, neutralChroma, 0, 0), scale: sampleScale),
             clearUniforms: ClearUniforms(m: m, offset: simd_float3(yOff, cOff, cOff),
                                          chroma: simd_float4(chromaShift, neutralChroma, 0, 0),
-                                         scale: sampleScale, hdr: isPQ ? 1 : 0, cleanup: 0),
+                                         scale: sampleScale, hdr: isPQ ? 1 : 0, cleanup: 0,
+                                         restorationMode: 0, restorationStrength: 0),
             isTenBit: tenBit, isHDR: isPQ)
     }
 
@@ -1301,7 +1319,8 @@ final class RenderView: NSView {
 
 
     /// Pre-render: decoded planes -> Clear colour conversion at 1080p -> one output-sized step.
-    /// Native copies the encoded RGB result unchanged; Clear uses EWA Lanczos into 1440p/4K.
+    /// Only the pre-render queue calls this after popping a decoded frame; displayLinkTick only
+    /// presents ready frames, so restoration stays on the 60 Hz source cadence.
     private func preRender(frame: QueuedFrame, slot: ReadyTexturePool.Slot,
                            out: (width: Int, height: Int), resolution: OutputResolution) -> ReadyFrame? {
         let native = resolution == .native
@@ -1310,7 +1329,9 @@ final class RenderView: NSView {
         frame.trace.markRenderStarted(CACurrentMediaTime())
         lock.lock()
         taken += 1
-        let cleaning = cleanup
+        let requestedRestoration = restorationMode
+        let budgetLocked = restorationBudget.status == .degradedLocked
+        let budgetEpoch = restorationEpoch
         lock.unlock()
         guard let info = describe(pb) else {
             if !warnedFormat {
@@ -1322,7 +1343,9 @@ final class RenderView: NSView {
             lock.unlock()
             return nil
         }
-        let cleaned = cleaning && !info.isTenBit
+        let effectiveRestoration = RestorationMode.effective(
+            requestedRestoration, isTenBit: info.isTenBit, budgetLocked: budgetLocked)
+        let cleaned = effectiveRestoration == .classic
 
         let srcW = CVPixelBufferGetWidth(pb), srcH = CVPixelBufferGetHeight(pb)
         let tenBit = info.isTenBit
@@ -1381,7 +1404,9 @@ final class RenderView: NSView {
             return nil
         }
         var clearUniforms = info.clearUniforms
-        clearUniforms.cleanup = cleaned ? 1 : 0
+        clearUniforms.cleanup = 0
+        clearUniforms.restorationMode = effectiveRestoration.shaderValue
+        clearUniforms.restorationStrength = cleaned ? 1 : 0
         decodeEncoder.setRenderPipelineState(clearPipeline)
         decodeEncoder.setFragmentTexture(luma, index: 0)
         decodeEncoder.setFragmentTexture(chroma, index: 1)
@@ -1436,9 +1461,11 @@ final class RenderView: NSView {
 
         let outSize = (outW, outH)
         let modeLine = "native \(srcH)p60 \(info.isHDR ? "HDR10" : "SDR")"
-            + (cleaned ? " clean" : "") + " · "
+            + (cleaned ? " classic" : "") + " · "
             + (native ? "\(resolution.label) \(resolution.size.width)x\(resolution.size.height)"
                       : "Clear \(resolution.label) \(outW)x\(outH)")
+        let observedRestoration = cleaned
+        let observedEpoch = budgetEpoch
         cb.addCompletedHandler { [weak self] cb in
             _ = (lumaRef, chromaRef, pb)
             let gpuStart = cb.gpuStartTime
@@ -1453,7 +1480,20 @@ final class RenderView: NSView {
                 self.lastCBStatus = String(describing: cb.status)
                 self.lastCBError = cb.error.map { String(describing: $0) } ?? "none"
                 if cb.status != .completed { self.cbStatusErrors += 1 }
+                var degraded = false
+                if observedRestoration, cb.status == .completed, ms > 0,
+                   observedEpoch == self.restorationEpoch {
+                    let before = self.restorationBudget.status
+                    self.restorationBudget = RestorationBudgetPolicy.observe(
+                        self.restorationBudget, totalGpuMs: ms,
+                        budgetMs: RenderView.restorationFrameBudgetMs)
+                    degraded = before != .degradedLocked
+                        && self.restorationBudget.status == .degradedLocked
+                }
                 self.lock.unlock()
+                if degraded {
+                    print("render: restoration degraded locked")
+                }
                 self.preRenderWake.signal()
             }
             self?.telemetryQueue.async { [weak self] in
diff --git a/Sources/PS5Stream/SettingsPanel.swift b/Sources/PS5Stream/SettingsPanel.swift
index 89a95ee..c7204c7 100644
--- a/Sources/PS5Stream/SettingsPanel.swift
+++ b/Sources/PS5Stream/SettingsPanel.swift
@@ -1,4 +1,4 @@
-// The whole settings surface: native stream readout, output resolution, Artifact clean-up,
+// The whole settings surface: native stream readout, output resolution, restoration mode,
 // latency, the in-app performance HUD, audio/microphone and controller vibration.
 
 import AppKit
@@ -11,7 +11,7 @@ final class SettingsPanel: NSVisualEffectView {
     var audioVolume: (() -> Float?)?
     var setAudioVolume: ((Float) -> Void)?
 
-    private let cleanup = NSButton(checkboxWithTitle: "Artifact clean-up", target: nil, action: nil)
+    private let restoration = NSPopUpButton(frame: .zero, pullsDown: false)
     private let hud = NSButton(checkboxWithTitle: "Performance HUD", target: nil, action: nil)
     private let hudOpacity = NSSlider(value: 0.45, minValue: 0.1, maxValue: 1, target: nil, action: nil)
     private let hudNote = NSTextField(labelWithString: "")
@@ -28,10 +28,26 @@ final class SettingsPanel: NSVisualEffectView {
     private let sharpnessNote = NSTextField(labelWithString: "")
     private let reset = NSButton(title: "Reset to defaults", target: nil, action: nil)
     private var sharpnessRow: NSView?
+    private var trackingMenus = Set<ObjectIdentifier>()
+    private var menuObservers: [NSObjectProtocol] = []
 
     init(renderView: RenderView) {
         self.renderView = renderView
         super.init(frame: .zero)
+        let center = NotificationCenter.default
+        menuObservers = [
+            center.addObserver(forName: NSMenu.didBeginTrackingNotification,
+                               object: nil, queue: .main) { [weak self] notification in
+                guard let self, let menu = notification.object as? NSMenu else { return }
+                self.trackingMenus.insert(ObjectIdentifier(menu))
+            },
+            center.addObserver(forName: NSMenu.didEndTrackingNotification,
+                               object: nil, queue: .main) { [weak self] notification in
+                guard let self, let menu = notification.object as? NSMenu else { return }
+                self.trackingMenus.remove(ObjectIdentifier(menu))
+                if self.trackingMenus.isEmpty { self.refresh() }
+            },
+        ]
         material = .hudWindow
         blendingMode = .withinWindow
         state = .active
@@ -67,6 +83,9 @@ final class SettingsPanel: NSVisualEffectView {
         mode.addItems(withTitles: StreamMode.allCases.map(\.label))
         mode.target = self
         mode.action = #selector(modeChanged)
+        restoration.addItems(withTitles: RestorationMode.displayCases.map(\.label))
+        restoration.target = self
+        restoration.action = #selector(restorationChanged)
 
         sharpness.target = self
         sharpness.action = #selector(sharpnessChanged)
@@ -78,7 +97,6 @@ final class SettingsPanel: NSVisualEffectView {
         reset.target = self
         reset.action = #selector(resetToDefaults)
 
-        cleanup.target = self; cleanup.action = #selector(toggled(_:))
         hud.target = self; hud.action = #selector(toggled(_:))
         mic.target = self; mic.action = #selector(toggled(_:))
 
@@ -117,7 +135,7 @@ final class SettingsPanel: NSVisualEffectView {
         let stack = NSStackView(views: [
             header,
             row("Stream", stream),
-            row("Clean-up", cleanup),
+            row("Restoration", restoration),
             row("Mode", mode, modeNote),
             row("Resolution", outputResolution),
             sharpnessRow,
@@ -147,21 +165,19 @@ final class SettingsPanel: NSVisualEffectView {
 
     func refresh() {
         guard let v = renderView else { return }
-        cleanup.state = v.cleanup ? .on : .off
+        if let index = RestorationMode.displayCases.firstIndex(of: v.restorationMode) {
+            setPopupSelection(restoration, index: index)
+        }
 
         hud.state = v.hudEnabled ? .on : .off
         hudOpacity.floatValue = Float(v.hudOpacity)
         hudNote.stringValue = String(format: "Opacity %.0f%% · applies live", v.hudOpacity * 100)
-        // refresh runs while a popup menu may be tracking. Re-selecting an open popup can
-        // leave duplicate checkmarks, so only change the selection when it is stale.
-        if let index = StreamMode.allCases.firstIndex(of: v.streamMode),
-           mode.indexOfSelectedItem != index {
-            mode.selectItem(at: index)
+        if let index = StreamMode.allCases.firstIndex(of: v.streamMode) {
+            setPopupSelection(mode, index: index)
         }
         modeNote.stringValue = v.streamMode.note
-        if let index = OutputResolution.allCases.firstIndex(of: v.outputResolution),
-           outputResolution.indexOfSelectedItem != index {
-            outputResolution.selectItem(at: index)
+        if let index = OutputResolution.allCases.firstIndex(of: v.outputResolution) {
+            setPopupSelection(outputResolution, index: index)
         }
         sharpness.floatValue = Float(v.sharpness)
         sharpnessRow?.isHidden = v.outputResolution == .native
@@ -196,6 +212,14 @@ final class SettingsPanel: NSVisualEffectView {
         done()
     }
 
+    @objc private func restorationChanged() {
+        let modes = RestorationMode.displayCases
+        let index = min(max(restoration.indexOfSelectedItem, 0), modes.count - 1)
+        guard RestorationMode.publicCases.contains(modes[index]) else { return }
+        renderView?.setRestorationMode(modes[index])
+        done()
+    }
+
     @objc private func sharpnessChanged() {
         renderView?.setSharpness(Double(sharpness.floatValue))
         sharpnessNote.stringValue = String(format: "Luma RCAS %.2f · Clear", sharpness.floatValue)
@@ -211,7 +235,6 @@ final class SettingsPanel: NSVisualEffectView {
     @objc private func toggled(_ b: NSButton) {
         guard let v = renderView else { return }
         switch b {
-        case cleanup: v.setCleanup(b.state == .on)
         case hud: v.setHUDEnabled(b.state == .on)
         case mic: toggleMic?()
         default: break
@@ -234,11 +257,34 @@ final class SettingsPanel: NSVisualEffectView {
         vibrationNote.stringValue = String(format: "Haptics %.0f%%", vibration.floatValue * 100)
     }
 
+    /// Never mutate a popup while its menu is tracking: AppKit can leave the old and new
+    /// items checked. Closing the menu refreshes once and applies the desired selection.
+    private func setPopupSelection(_ popup: NSPopUpButton, index: Int) {
+        guard trackingMenus.isEmpty else { return }
+        if popup.indexOfSelectedItem != index {
+            popup.selectItem(at: index)
+        }
+        normalizePopup(popup)
+    }
+
+    /// Exactly one checked item, even if AppKit left a stale duplicate checkmark.
+    private func normalizePopup(_ popup: NSPopUpButton) {
+        let selected = popup.indexOfSelectedItem
+        for (offset, item) in popup.itemArray.enumerated() {
+            let wanted: NSControl.StateValue = offset == selected ? .on : .off
+            if item.state != wanted { item.state = wanted }
+        }
+    }
+
     @objc private func hide() { renderView?.onToggleSettings?() }
 
     private func done() {
-        refresh()
         if let v = renderView { window?.makeFirstResponder(v) }
+        DispatchQueue.main.async { [weak self] in self?.refresh() }
+    }
+
+    deinit {
+        for observer in menuObservers { NotificationCenter.default.removeObserver(observer) }
     }
 }
 
diff --git a/Sources/PS5Stream/main.swift b/Sources/PS5Stream/main.swift
index 940473f..ad6b67c 100644
--- a/Sources/PS5Stream/main.swift
+++ b/Sources/PS5Stream/main.swift
@@ -1,10 +1,10 @@
 // PS5Stream: native PS5 Remote Play for Apple silicon. The stream is a fixed 1080p60 SDR
 // transport, rendered natively into a 1920×1080 drawable and aspect-fit to the window.
 //
-//   PS5Stream --host 192.168.1.20 [--bitrate 100000] [--no-dualsense] [--windowed] [--screen builtin] [--on-quit ask|rest|keep] [--hud|--no-hud] [--hud-opacity 0.35] [--verbose]
+//   PS5Stream --host 192.168.1.20 [--bitrate 100000] [--no-dualsense] [--windowed] [--screen builtin] [--on-quit ask|rest|keep] [--hud|--no-hud] [--hud-opacity 0.35] [--dump-sequence N] [--verbose]
 //   PS5Stream --file clip.mov          (offline test of the render pipeline)
 //
-// Keys: D toggles artifact clean-up, V dumps the next decoded frame, M toggles the microphone,
+// Keys: D toggles restoration, V dumps the next decoded frame, M toggles the microphone,
 // S or Cmd-, shows settings, Cmd-Q quits, Cmd-Ctrl-F full screen.
 // Without a controller: arrows = d-pad, Return = cross, Esc = circle, P = PS, O = options, T = touchpad.
 
@@ -43,6 +43,7 @@ struct Options {
     var builtinScreen = false
     var testOverlayScreen: Int?
     var dumpFrame = false
+    var dumpSequence: Int?
     var hudEnabled = (UserDefaults.standard.object(forKey: "hudEnabled") as? NSNumber)?.boolValue ?? true
     var hudOpacity = (UserDefaults.standard.object(forKey: "hudOpacity") as? NSNumber)?.doubleValue ?? 0.35
 
@@ -62,6 +63,7 @@ struct Options {
             case "--seconds": seconds = it.next().flatMap { Double($0) }
             case "--test-feedback": testFeedback = true
             case "--dump-frame": dumpFrame = true
+            case "--dump-sequence": dumpSequence = it.next().flatMap(Int.init)
             case "--hdr": hdr = true
             case "--no-hdr": hdr = false
             case "--hdr-switch-after": hdrSwitchAfter = it.next().flatMap(Double.init)
@@ -161,7 +163,11 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
         let view = RenderView(frame: .zero)
         view.setHUDEnabled(options.hudEnabled)
         view.setHUDOpacity(options.hudOpacity)
-        if options.dumpFrame { view.armFrameDump() }
+        if let count = options.dumpSequence {
+            FrameDump.armSequence(count: count)
+        } else if options.dumpFrame {
+            view.armFrameDump()
+        }
         view.onMemoryPressure = { [weak self] in
             guard let self else { return }
             self.streaming = false
@@ -250,7 +256,10 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
         client.decoder.onFrame = { [weak view] pb, decodedAt, receivedAt in
             view?.submit(pb, decodeAt: decodedAt, receivedAt: receivedAt)
         }
-        client.onQuit = { [weak self] reason in
+        client.decoder.onPacketStats = { stats in
+            FrameDump.notePacketStats(stats)
+        }
+        client.onQuit = { [weak self, weak view] reason in
             guard let self else { return }
             if self.intentionalStop {
                 self.intentionalStop = false
@@ -265,6 +274,7 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
                 print("stream: console busy, retrying in 3 s (\(self.retries)/5)")
                 self.client.stop()
                 DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
+                    view?.resetRestorationBudget()
                     _ = self.client.start(host: host, pairing: pairing,
                                           dualsense: self.options.dualsense, bitrateKbps: self.options.bitrate,
                                           hdr: self.options.hdr)
@@ -358,6 +368,7 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
                 return
             }
             DispatchQueue.main.async {
+                view.resetRestorationBudget()
                 guard let self else { return }
                 guard self.client.start(host: host, pairing: pairing, dualsense: dualsense,
                                         bitrateKbps: bitrate, hdr: self.options.hdr) else {
@@ -366,11 +377,11 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
                 self.streaming = true
                 print("stream: DualSense features \(dualsense ? "on" : "off (--no-dualsense)")\(dualsense && !Input.dualSensePresent ? " (controller not seen yet)" : "")")
                 print("stream: connecting to \(host) (1920x1080@60 requested, \(bitrate) kbps, \(self.options.hdr ? "HDR10 requested" : "SDR"))\(dualsense ? ", DualSense features" : "")")
-                self.scheduleHDRSwitch(host: host, pairing: pairing)
+                self.scheduleHDRSwitch(host: host, pairing: pairing, view: view)
             }
         }
     }
-    private func scheduleHDRSwitch(host: String, pairing: Pairing) {
+    private func scheduleHDRSwitch(host: String, pairing: Pairing, view: RenderView) {
         guard let delay = options.hdrSwitchAfter, !hdrSwitchScheduled else { return }
         hdrSwitchScheduled = true
         print("test: HDR request switches after \(delay) s")
@@ -384,6 +395,7 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
             self.client.stop()
             DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.intentionalStop = false }
             DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
+                view.resetRestorationBudget()
                 let ok = self.client.start(host: host, pairing: pairing,
                                            dualsense: self.options.dualsense,
                                            bitrateKbps: self.options.bitrate,
diff --git a/Sources/RenderShaders/ClearShaderSource.swift b/Sources/RenderShaders/ClearShaderSource.swift
index 5737e22..735430f 100644
--- a/Sources/RenderShaders/ClearShaderSource.swift
+++ b/Sources/RenderShaders/ClearShaderSource.swift
@@ -9,6 +9,8 @@ struct ClearUniforms {
     float scale;
     float hdr;
     float cleanup;
+    uint restorationMode;
+    float restorationStrength;
 };
 struct ClearScaleUniforms { float hdr; };
 
@@ -100,6 +102,7 @@ static float2 chromaBicubic(texture2d<float> chroma, texture2d<float> luma,
     float2 f = coord - base;
     float2 lumaDelta = lumaUV - chromaUV;
     float centerLuma = luma.sample(linear_s, lumaUV).r;
+    float2 linearC = chroma.sample(linear_s, chromaUV).rg;
     float2 c = float2(0.0);
     float2 lo = float2(1.0);
     float2 hi = float2(0.0);
@@ -119,7 +122,10 @@ static float2 chromaBicubic(texture2d<float> chroma, texture2d<float> luma,
             wsum += w;
         }
     }
-    float2 outColor = c / max(wsum, 0.0001);
+    // Constant chroma must stay constant. When high-contrast luma collapses every guide
+    // weight, blend continuously toward the bilinear base instead of dividing by 1e-4.
+    const float eps = 1e-4;
+    float2 outColor = (c + eps * linearC) / (wsum + eps);
     return hdr > 0.5 ? clamp(outColor, lo, hi) : clamp(outColor, 0.0, 1.0);
 }
 static float debandHash(float2 p) {
@@ -134,15 +140,16 @@ static float3 sampleEncodedRGB(texture2d<float> luma, texture2d<float> chroma,
     return clamp(u.m * ycc, 0.0, 1.0);
 }
 
-// RGB-domain deband on the 1080p stream before BT.1886 / sigmoidize. Four
-// symmetric wide-radius samples straddle HEVC's flat gradient steps; a sample
-// outside threshold protects text and icon edges without a 3x3 fetch loop.
+// RGB-domain deband on the 1080p stream before BT.1886 / sigmoidize. Four wide-radius
+// samples straddle flat gradient steps; a sample outside the threshold protects text and
+// icon edges. `center` is the RGB to keep at edges; `applyGrain` is false for Classic and
+// true only for the offline legacy comparison.
 static float3 debandRGB(texture2d<float> luma, texture2d<float> chroma,
-                        float2 uv, constant ClearUniforms &u) {
+                        float2 uv, constant ClearUniforms &u,
+                        float3 center, bool applyGrain) {
     float2 size = float2(luma.get_width(), luma.get_height());
     float2 texel = 1.0 / size;
     float2 pixel = floor(uv * size);
-    float3 center = sampleEncodedRGB(luma, chroma, uv, u);
     float3 lo = center, hi = center;
     for (int yy = -1; yy <= 1; ++yy) {
         for (int xx = -1; xx <= 1; ++xx) {
@@ -172,11 +179,41 @@ static float3 debandRGB(texture2d<float> luma, texture2d<float> chroma,
     float3 edge = 1.0 - step(float3(threshold), maxDiff);
     float3 w = t * edge;
     float3 rec = mix(center, avg, w);
-    float grain = (debandHash(pixel + 43.0) - 0.5) * 2.0 * 0.006;
+    float grain = applyGrain ? (debandHash(pixel + 43.0) - 0.5) * 2.0 * 0.006 : 0.0;
     float gate = step(2.0 / 255.0, dot(center, float3(0.2126, 0.7152, 0.0722)));
     return clamp(rec + grain * w * gate, 0.0, 1.0);
 }
 
+// Phase A luma restoration: a soft-gated 3x3 bilateral. Spatial weights are a
+// smooth 1-2-1 kernel; range weights are a continuous Gaussian. The flatness
+// gate keeps text and hard edges out of the filter. Strength is applied once by
+// the caller after deband, so this helper returns the fully filtered result.
+static float restorationLuma(texture2d<float> luma, float2 uv, float2 texel) {
+    constexpr sampler s(filter::linear, address::clamp_to_edge);
+    const float twoSigmaSq = 0.0006;
+    float center = luma.sample(s, uv).r;
+    float sum = center * 4.0;
+    float weight = 4.0;
+    float lo = center, hi = center;
+    for (int yy = -1; yy <= 1; ++yy) {
+        for (int xx = -1; xx <= 1; ++xx) {
+            if (xx == 0 && yy == 0) { continue; }
+            float v = luma.sample(s, uv + float2(float(xx), float(yy)) * texel).r;
+            float spatial = (xx == 0 || yy == 0) ? 2.0 : 1.0;
+            float d = v - center;
+            float wr = exp(-(d * d) / twoSigmaSq);
+            sum += v * spatial * wr;
+            weight += spatial * wr;
+            lo = min(lo, v);
+            hi = max(hi, v);
+        }
+    }
+    float range = hi - lo;
+    float flatGate = 1.0 - smoothstep(0.003, 0.02, range);
+    float filtered = sum / weight;
+    return mix(center, filtered, flatGate);
+}
+
 fragment float4 clearfrag(VOut in [[stage_in]],
                           texture2d<float> luma [[texture(0)]],
                           texture2d<float> chroma [[texture(1)]],
@@ -184,14 +221,29 @@ fragment float4 clearfrag(VOut in [[stage_in]],
                           constant float *forward [[buffer(1)]]) {
     constexpr sampler s(filter::linear, address::clamp_to_edge);
     float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
-    float2 cr = chromaBicubic(chroma, luma, in.uv, cuv, u.hdr);
+    float2 baseChroma = chromaBicubic(chroma, luma, in.uv, cuv, u.hdr);
+    float2 cr = baseChroma;
     if (u.chroma.y > 0.5) { cr = float2(0.5); }
     float3 ycc = float3(luma.sample(s, in.uv).r, cr.r, cr.g) * u.scale - u.offset;
     float3 rgb = clamp(u.m * ycc, 0.0, 1.0);
     if (u.hdr > 0.5) { return float4(rgb, 1.0); }
     rgb = clamp(rgb, 0.0, 1.0);
-    if (u.cleanup > 0.5) {
-        rgb = debandRGB(luma, chroma, in.uv, u);
+    if (u.restorationMode == 1u) {
+        float strength = clamp(u.restorationStrength, 0.0, 1.0);
+        if (strength > 0.0) {
+            float2 texel = 1.0 / float2(luma.get_width(), luma.get_height());
+            float rl = restorationLuma(luma, in.uv, texel);
+            float2 rc = baseChroma;
+            if (u.chroma.y > 0.5) { rc = float2(0.5); }
+            float3 rycc = float3(rl, rc.r, rc.g) * u.scale - u.offset;
+            float3 restored = clamp(u.m * rycc, 0.0, 1.0);
+            float3 debanded = debandRGB(luma, chroma, in.uv, u, restored, false);
+            rgb = mix(rgb, debanded, strength);
+        }
+    } else if (u.restorationMode == 2u || u.cleanup > 0.5) {
+        // Offline comparison only (legacy deband with grain). Live paths send mode 0 or 1.
+        rgb = debandRGB(luma, chroma, in.uv, u,
+                        sampleEncodedRGB(luma, chroma, in.uv, u), true);
     }
     float3 lin = float3(forward[clamp(uint(rgb.r * 4095.0), 0u, 4095u)],
                         forward[clamp(uint(rgb.g * 4095.0), 0u, 4095u)],
diff --git a/Tests/FramePlanningTests/FramePacketStatsTests.swift b/Tests/FramePlanningTests/FramePacketStatsTests.swift
new file mode 100644
index 0000000..bffec5b
--- /dev/null
+++ b/Tests/FramePlanningTests/FramePacketStatsTests.swift
@@ -0,0 +1,31 @@
+import XCTest
+@testable import FramePlanning
+
+final class FramePacketStatsTests: XCTestCase {
+    func testClassifyMarksIRAPAndIDR() {
+        let stats = FramePacketStats.classify(
+            nalTypes: [32, 33, 34, 19], bytes: 1_234, receivedAt: 12.5)
+
+        XCTAssertEqual(stats.bytes, 1_234)
+        XCTAssertEqual(stats.receivedAt, 12.5)
+        XCTAssertEqual(stats.nalTypes, [32, 33, 34, 19])
+        XCTAssertTrue(stats.isIRAP)
+        XCTAssertTrue(stats.isIDR)
+    }
+
+    func testClassifyNonIRAPPictureIsNeitherIRAPNorIDR() {
+        let stats = FramePacketStats.classify(
+            nalTypes: [32, 33, 34, 1], bytes: 80, receivedAt: 0)
+
+        XCTAssertFalse(stats.isIRAP)
+        XCTAssertFalse(stats.isIDR)
+    }
+
+    func testClassifyEmptyNALListIsNeitherIRAPNorIDR() {
+        let stats = FramePacketStats.classify(nalTypes: [], bytes: 0, receivedAt: 0)
+
+        XCTAssertFalse(stats.isIRAP)
+        XCTAssertFalse(stats.isIDR)
+        XCTAssertEqual(stats.nalTypes, [])
+    }
+}
diff --git a/Tests/FramePlanningTests/OutputResolutionTests.swift b/Tests/FramePlanningTests/OutputResolutionTests.swift
index dac8db8..ff9cb10 100644
--- a/Tests/FramePlanningTests/OutputResolutionTests.swift
+++ b/Tests/FramePlanningTests/OutputResolutionTests.swift
@@ -29,6 +29,7 @@ final class OutputResolutionTests: XCTestCase {
     func testResettableKeysExcludeConnectionPreferencesAndMigrationSentinel() {
         let keys = SettingsDefaults.productKeys
         XCTAssertTrue(keys.contains("cleanup"))
+        XCTAssertTrue(keys.contains("restorationMode"))
         XCTAssertTrue(keys.contains("lowLatency"))
         XCTAssertTrue(keys.contains("frameGeneration"))
         XCTAssertTrue(keys.contains("outputResolution"))
diff --git a/Tests/FramePlanningTests/RestorationModeTests.swift b/Tests/FramePlanningTests/RestorationModeTests.swift
new file mode 100644
index 0000000..32a4fee
--- /dev/null
+++ b/Tests/FramePlanningTests/RestorationModeTests.swift
@@ -0,0 +1,74 @@
+import XCTest
+@testable import FramePlanning
+
+final class RestorationModeTests: XCTestCase {
+    func testMissingRestorationDefaultsOff() {
+        XCTAssertEqual(SettingsMigration.restorationMode(from: [:]), .off)
+    }
+
+    func testCleanupTrueMigratesToClassic() {
+        XCTAssertEqual(SettingsMigration.restorationMode(from: ["cleanup": true]), .classic)
+    }
+
+    func testCleanupFalseMigratesToOff() {
+        XCTAssertEqual(SettingsMigration.restorationMode(from: ["cleanup": false]), .off)
+    }
+
+    func testStoredRestorationWinsOverCleanupAlias() {
+        XCTAssertEqual(
+            SettingsMigration.restorationMode(from: [
+                "restorationMode": "classic",
+                "cleanup": false,
+            ]),
+            .classic)
+    }
+
+    func testInvalidRestorationFallsBackWithoutUsingLegacyAlias() {
+        XCTAssertEqual(
+            SettingsMigration.restorationMode(from: [
+                "restorationMode": "bogus",
+                "cleanup": true,
+            ]),
+            .off)
+    }
+
+    func testLegacyClearIsNotPublic() {
+        XCTAssertFalse(RestorationMode.publicCases.contains(.legacyClear))
+        XCTAssertTrue(RestorationMode.publicCases.contains(.classic))
+    }
+
+    func testShaderValueMapping() {
+        XCTAssertEqual(RestorationMode.off.shaderValue, 0)
+        XCTAssertEqual(RestorationMode.classic.shaderValue, 1)
+        XCTAssertEqual(RestorationMode.legacyClear.shaderValue, 2)
+        XCTAssertEqual(RestorationMode.neural.shaderValue, 0)
+    }
+
+    func testDisplayCasesHideNeural() {
+        XCTAssertEqual(RestorationMode.displayCases, [.off, .classic])
+    }
+
+    func testEffectiveModeRunsClassicForSDR() {
+        XCTAssertEqual(
+            RestorationMode.effective(.classic, isTenBit: false, budgetLocked: false),
+            .classic)
+    }
+
+    func testEffectiveModeBypassesHDR() {
+        XCTAssertEqual(
+            RestorationMode.effective(.classic, isTenBit: true, budgetLocked: false),
+            .off)
+    }
+
+    func testEffectiveModeBypassesBudgetLock() {
+        XCTAssertEqual(
+            RestorationMode.effective(.classic, isTenBit: false, budgetLocked: true),
+            .off)
+    }
+
+    func testEffectiveModeStaysOff() {
+        XCTAssertEqual(
+            RestorationMode.effective(.off, isTenBit: false, budgetLocked: false),
+            .off)
+    }
+}
diff --git a/Tests/FramePlanningTests/ShaderCompileTests.swift b/Tests/FramePlanningTests/ShaderCompileTests.swift
index 19ad4c5..421d2ab 100644
--- a/Tests/FramePlanningTests/ShaderCompileTests.swift
+++ b/Tests/FramePlanningTests/ShaderCompileTests.swift
@@ -7,7 +7,9 @@ final class ShaderCompileTests: XCTestCase {
         guard let device = MTLCreateSystemDefaultDevice() else {
             throw XCTSkip("Metal device unavailable")
         }
-        XCTAssertNoThrow(try device.makeLibrary(
-            source: renderShaderSource + clearShaderSource, options: nil))
+        let library = try device.makeLibrary(
+            source: renderShaderSource + clearShaderSource, options: nil)
+        XCTAssertTrue(library.functionNames.contains("clearfrag"))
+        XCTAssertFalse(library.functionNames.contains("restorationLuma"))
     }
 }

--- NEW FILE: Sources/FramePlanning/RestorationBudgetPolicy.swift ---
diff --git a/Sources/FramePlanning/RestorationBudgetPolicy.swift b/Sources/FramePlanning/RestorationBudgetPolicy.swift
new file mode 100644
index 0000000..2e501b6
--- /dev/null
+++ b/Sources/FramePlanning/RestorationBudgetPolicy.swift
@@ -0,0 +1,41 @@
+import Foundation
+
+/// Pure budget policy for the SDR restoration pass. The policy counts consecutive whole
+/// `preRender` frames over budget; after `overBudgetLimit` it locks restoration off until an
+/// explicit reset (user mode change or stream reconnect). It never recovers from the off state,
+/// which is the oscillation trap.
+public enum RestorationBudgetPolicy {
+    public static let overBudgetLimit = 3
+
+    public enum Status: Equatable, Sendable {
+        case active
+        case degradedLocked
+    }
+
+    public struct State: Equatable, Sendable {
+        public var status: Status
+        public var overBudgetStreak: Int
+
+        public init(status: Status = .active, overBudgetStreak: Int = 0) {
+            self.status = status
+            self.overBudgetStreak = overBudgetStreak
+        }
+    }
+
+    public static func observe(_ state: State, totalGpuMs: Double, budgetMs: Double) -> State {
+        guard state.status == .active else { return state }
+        guard totalGpuMs.isFinite, budgetMs.isFinite, budgetMs > 0 else { return state }
+        guard totalGpuMs > budgetMs else {
+            return State(status: .active, overBudgetStreak: 0)
+        }
+        let streak = state.overBudgetStreak + 1
+        if streak >= overBudgetLimit {
+            return State(status: .degradedLocked, overBudgetStreak: streak)
+        }
+        return State(status: .active, overBudgetStreak: streak)
+    }
+
+    public static func reset() -> State {
+        State()
+    }
+}

--- NEW FILE: Tests/FramePlanningTests/ClearChromaRegressionTests.swift ---
diff --git a/Tests/FramePlanningTests/ClearChromaRegressionTests.swift b/Tests/FramePlanningTests/ClearChromaRegressionTests.swift
new file mode 100644
index 0000000..e8979e6
--- /dev/null
+++ b/Tests/FramePlanningTests/ClearChromaRegressionTests.swift
@@ -0,0 +1,246 @@
+import Metal
+import RenderShaders
+import XCTest
+import simd
+
+/// Regression for the `chromaBicubic` luma-weight collapse: constant chroma plus a white luma
+/// line must stay magenta, not turn green, and the adjacent rows must not pick up the line's luma.
+final class ClearChromaRegressionTests: XCTestCase {
+    private struct ClearUniforms {
+        var matrix: simd_float3x3
+        var offset: simd_float3
+        var chroma: simd_float4
+        var scale: Float
+        var hdr: Float
+        var cleanup: Float
+        var restorationMode: UInt32
+        var restorationStrength: Float
+    }
+
+    func testConstantChromaWhiteLineStaysMagenta() throws {
+        try assertConstantChroma(width: 16, height: 16, whiteRow: 8)
+    }
+
+    func testConstantChroma1080pRows308to310() throws {
+        try assertConstantChroma(width: 1920, height: 1080, whiteRow: 309)
+    }
+
+    func testTinyRestoreStrengthDoesNotJumpDeband() throws {
+        let off = try renderRamp(width: 32, height: 32, mode: 0, strength: 0)
+        let zero = try renderRamp(width: 32, height: 32, mode: 1, strength: 0)
+        let tiny = try renderRamp(width: 32, height: 32, mode: 1, strength: 0.001)
+        XCTAssertEqual(zero, off, "strength=0 must be exactly Off")
+
+        var maxDelta = 0
+        var index = 0
+        while index < off.count {
+            for channel in 0..<3 {
+                maxDelta = max(maxDelta, abs(Int(off[index + channel]) - Int(tiny[index + channel])))
+            }
+            index += 4
+        }
+        XCTAssertLessThanOrEqual(maxDelta, 1,
+                                  "strength 0.001 jumped the deband by \(maxDelta) codes")
+    }
+
+
+    private func assertConstantChroma(width: Int, height: Int, whiteRow: Int) throws {
+        guard let device = MTLCreateSystemDefaultDevice() else {
+            throw XCTSkip("Metal device unavailable")
+        }
+        let library = try device.makeLibrary(
+            source: renderShaderSource + clearShaderSource, options: nil)
+        let vertex = try XCTUnwrap(library.makeFunction(name: "vmain"))
+        let fragment = try XCTUnwrap(library.makeFunction(name: "clearfrag"))
+        let descriptor = MTLRenderPipelineDescriptor()
+        descriptor.vertexFunction = vertex
+        descriptor.fragmentFunction = fragment
+        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
+        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
+
+        let chromaWidth = width / 2
+        let chromaHeight = height / 2
+        let luma = try makeTexture(device, format: .r8Unorm, width: width, height: height,
+                                   usage: .shaderRead)
+        let chroma = try makeTexture(device, format: .rg8Unorm, width: chromaWidth,
+                                     height: chromaHeight, usage: .shaderRead)
+        let output = try makeTexture(device, format: .rgba8Unorm, width: width, height: height,
+                                     usage: [.shaderRead, .renderTarget])
+
+        var lumaBytes = [UInt8](repeating: 142, count: width * height)
+        for x in 0..<width {
+            lumaBytes[whiteRow * width + x] = 235
+        }
+        lumaBytes.withUnsafeBytes { bytes in
+            luma.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
+                         withBytes: bytes.baseAddress!, bytesPerRow: width)
+        }
+
+        var chromaBytes = [UInt8](repeating: 0, count: chromaWidth * chromaHeight * 2)
+        for index in stride(from: 0, to: chromaBytes.count, by: 2) {
+            chromaBytes[index] = 134
+            chromaBytes[index + 1] = 134
+        }
+        chromaBytes.withUnsafeBytes { bytes in
+            chroma.replace(region: MTLRegionMake2D(0, 0, chromaWidth, chromaHeight), mipmapLevel: 0,
+                           withBytes: bytes.baseAddress!, bytesPerRow: width)
+        }
+
+        let forward = (0..<4096).map { Float($0) / 4095.0 }
+        let forwardBuffer = try XCTUnwrap(device.makeBuffer(
+            bytes: forward, length: 4096 * MemoryLayout<Float>.stride, options: .storageModeShared))
+        let queue = try XCTUnwrap(device.makeCommandQueue())
+        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
+        let pass = MTLRenderPassDescriptor()
+        pass.colorAttachments[0].texture = output
+        pass.colorAttachments[0].loadAction = .clear
+        pass.colorAttachments[0].storeAction = .store
+        let encoder = try XCTUnwrap(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
+        encoder.setViewport(MTLViewport(originX: 0, originY: 0,
+                                        width: Double(width), height: Double(height),
+                                        znear: 0, zfar: 1))
+        encoder.setRenderPipelineState(pipeline)
+        encoder.setFragmentTexture(luma, index: 0)
+        encoder.setFragmentTexture(chroma, index: 1)
+        var uniforms = ClearUniforms(
+            matrix: fullRangeBT709(),
+            offset: simd_float3(0, 128.0 / 255.0, 128.0 / 255.0),
+            chroma: simd_float4(0.25, 0, 0, 0),
+            scale: 1,
+            hdr: 0,
+            cleanup: 0,
+            restorationMode: 0,
+            restorationStrength: 0)
+        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ClearUniforms>.stride, index: 0)
+        encoder.setFragmentBuffer(forwardBuffer, offset: 0, index: 1)
+        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
+        encoder.endEncoding()
+        commandBuffer.commit()
+        commandBuffer.waitUntilCompleted()
+
+        var raw = [UInt8](repeating: 0, count: width * height * 4)
+        raw.withUnsafeMutableBytes { bytes in
+            output.getBytes(bytes.baseAddress!, bytesPerRow: width * 4,
+                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
+        }
+
+        let sampleX = width >= 100 ? 200 : 2
+        func pixel(_ y: Int) -> (Int, Int, Int) {
+            let index = (y * width + sampleX) * 4
+            return (Int(raw[index]), Int(raw[index + 1]), Int(raw[index + 2]))
+        }
+
+        let white = pixel(whiteRow)
+        XCTAssertLessThanOrEqual(white.1, white.0,
+                                 "white line turned green at row \(whiteRow): \(white)")
+        XCTAssertLessThanOrEqual(white.1, white.2,
+                                 "white line turned green at row \(whiteRow): \(white)")
+
+        for y in [whiteRow - 1, whiteRow + 1] {
+            let background = pixel(y)
+            XCTAssertLessThan(background.1, 200,
+                              "background row \(y) picked up white-line luma: \(background)")
+            XCTAssertLessThanOrEqual(background.1, background.0,
+                                     "background row \(y) turned green: \(background)")
+            XCTAssertLessThanOrEqual(background.1, background.2,
+                                     "background row \(y) turned green: \(background)")
+        }
+    }
+
+    /// Renders a quantized ramp with constant chroma. `mode` and `strength` are passed straight
+    /// through to `clearfrag`, so the test exercises the real fragment pipeline.
+    private func renderRamp(width: Int, height: Int, mode: UInt32,
+                            strength: Float) throws -> [UInt8] {
+        guard let device = MTLCreateSystemDefaultDevice() else {
+            throw XCTSkip("Metal device unavailable")
+        }
+        let library = try device.makeLibrary(
+            source: renderShaderSource + clearShaderSource, options: nil)
+        let descriptor = MTLRenderPipelineDescriptor()
+        descriptor.vertexFunction = try XCTUnwrap(library.makeFunction(name: "vmain"))
+        descriptor.fragmentFunction = try XCTUnwrap(library.makeFunction(name: "clearfrag"))
+        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
+        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
+
+        let chromaWidth = width / 2
+        let chromaHeight = height / 2
+        let luma = try makeTexture(device, format: .r8Unorm, width: width, height: height,
+                                   usage: .shaderRead)
+        let chroma = try makeTexture(device, format: .rg8Unorm, width: chromaWidth,
+                                     height: chromaHeight, usage: .shaderRead)
+        let output = try makeTexture(device, format: .rgba8Unorm, width: width, height: height,
+                                     usage: [.shaderRead, .renderTarget])
+
+        var lumaBytes = [UInt8](repeating: 0, count: width * height)
+        for y in 0..<height {
+            let value = UInt8(130 + (y * 5) / 16)
+            for x in 0..<width { lumaBytes[y * width + x] = value }
+        }
+        lumaBytes.withUnsafeBytes { bytes in
+            luma.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
+                         withBytes: bytes.baseAddress!, bytesPerRow: width)
+        }
+        let chromaBytes = [UInt8](repeating: 134, count: chromaWidth * chromaHeight * 2)
+        chromaBytes.withUnsafeBytes { bytes in
+            chroma.replace(region: MTLRegionMake2D(0, 0, chromaWidth, chromaHeight),
+                           mipmapLevel: 0, withBytes: bytes.baseAddress!,
+                           bytesPerRow: chromaWidth * 2)
+        }
+
+        let forward = (0..<4096).map { Float($0) / 4095.0 }
+        let forwardBuffer = try XCTUnwrap(device.makeBuffer(
+            bytes: forward, length: 4096 * MemoryLayout<Float>.stride, options: .storageModeShared))
+        let queue = try XCTUnwrap(device.makeCommandQueue())
+        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
+        let pass = MTLRenderPassDescriptor()
+        pass.colorAttachments[0].texture = output
+        pass.colorAttachments[0].loadAction = .clear
+        pass.colorAttachments[0].storeAction = .store
+        let encoder = try XCTUnwrap(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
+        encoder.setViewport(MTLViewport(originX: 0, originY: 0,
+                                        width: Double(width), height: Double(height),
+                                        znear: 0, zfar: 1))
+        encoder.setRenderPipelineState(pipeline)
+        encoder.setFragmentTexture(luma, index: 0)
+        encoder.setFragmentTexture(chroma, index: 1)
+        var uniforms = ClearUniforms(
+            matrix: fullRangeBT709(),
+            offset: simd_float3(0, 128.0 / 255.0, 128.0 / 255.0),
+            chroma: simd_float4(0.25, 0, 0, 0),
+            scale: 1, hdr: 0, cleanup: 0,
+            restorationMode: mode, restorationStrength: strength)
+        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ClearUniforms>.stride, index: 0)
+        encoder.setFragmentBuffer(forwardBuffer, offset: 0, index: 1)
+        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
+        encoder.endEncoding()
+        commandBuffer.commit()
+        commandBuffer.waitUntilCompleted()
+
+        var raw = [UInt8](repeating: 0, count: width * height * 4)
+        raw.withUnsafeMutableBytes { bytes in
+            output.getBytes(bytes.baseAddress!, bytesPerRow: width * 4,
+                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
+        }
+        return raw
+    }
+
+    private func makeTexture(_ device: MTLDevice, format: MTLPixelFormat,
+                             width: Int, height: Int,
+                             usage: MTLTextureUsage) throws -> MTLTexture {
+        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
+            pixelFormat: format, width: width, height: height, mipmapped: false)
+        descriptor.usage = usage
+        descriptor.storageMode = .shared
+        return try XCTUnwrap(device.makeTexture(descriptor: descriptor))
+    }
+
+    private func fullRangeBT709() -> simd_float3x3 {
+        let kr: Float = 0.2126
+        let kb: Float = 0.0722
+        let kg: Float = 1 - kr - kb
+        return simd_float3x3(columns: (
+            simd_float3(1, 1, 1),
+            simd_float3(0, -2 * (1 - kb) * kb / kg, 2 * (1 - kb)),
+            simd_float3(2 * (1 - kr), -2 * (1 - kr) * kr / kg, 0)))
+    }
+}

--- NEW FILE: Tests/FramePlanningTests/RestorationBudgetPolicyTests.swift ---
diff --git a/Tests/FramePlanningTests/RestorationBudgetPolicyTests.swift b/Tests/FramePlanningTests/RestorationBudgetPolicyTests.swift
new file mode 100644
index 0000000..f1a4fcc
--- /dev/null
+++ b/Tests/FramePlanningTests/RestorationBudgetPolicyTests.swift
@@ -0,0 +1,66 @@
+import XCTest
+@testable import FramePlanning
+
+final class RestorationBudgetPolicyTests: XCTestCase {
+    func testTwoOverBudgetFramesKeepRunning() {
+        var state = RestorationBudgetPolicy.State()
+        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
+        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 18, budgetMs: 16.7)
+        XCTAssertEqual(state.status, .active)
+        XCTAssertEqual(state.overBudgetStreak, 2)
+    }
+
+    func testThirdConsecutiveOverBudgetFrameLocks() {
+        var state = RestorationBudgetPolicy.State()
+        for _ in 0..<3 {
+            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
+        }
+        XCTAssertEqual(state.status, .degradedLocked)
+    }
+
+    func testGoodFrameResetsOverBudgetStreak() {
+        var state = RestorationBudgetPolicy.State()
+        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
+        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
+        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 10, budgetMs: 16.7)
+        XCTAssertEqual(state.status, .active)
+        XCTAssertEqual(state.overBudgetStreak, 0)
+
+        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
+        state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
+        XCTAssertEqual(state.status, .active)
+        XCTAssertEqual(state.overBudgetStreak, 2)
+    }
+
+    func testEqualBudgetIsNotOverBudget() {
+        var state = RestorationBudgetPolicy.State()
+        for _ in 0..<3 {
+            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 16.7, budgetMs: 16.7)
+        }
+        XCTAssertEqual(state.status, .active)
+        XCTAssertEqual(state.overBudgetStreak, 0)
+    }
+
+    func testLockedStateStaysLockedAfterHundredsOfGoodFrames() {
+        var state = RestorationBudgetPolicy.State()
+        for _ in 0..<3 {
+            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
+        }
+        XCTAssertEqual(state.status, .degradedLocked)
+        for _ in 0..<100 {
+            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 1, budgetMs: 16.7)
+        }
+        XCTAssertEqual(state.status, .degradedLocked)
+    }
+
+    func testResetReturnsActiveState() {
+        var state = RestorationBudgetPolicy.State()
+        for _ in 0..<3 {
+            state = RestorationBudgetPolicy.observe(state, totalGpuMs: 17, budgetMs: 16.7)
+        }
+        XCTAssertEqual(state.status, .degradedLocked)
+        state = RestorationBudgetPolicy.reset()
+        XCTAssertEqual(state.status, .active)
+        XCTAssertEqual(state.overBudgetStreak, 0)
+    }
+}
```

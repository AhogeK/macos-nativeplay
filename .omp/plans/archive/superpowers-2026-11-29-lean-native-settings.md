# Lean Native Settings Refactor — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement task-by-task.

**Goal:** Cut the app back to a fixed 1080p60 SDR native renderer, five settings rows, dynamic in-app HUD, stream volume, and controller vibration.

**Architecture:** One 1920×1080 drawable scaled by `contentsGravity = .resizeAspect`; decoded planes → Artifact clean-up → colour conversion into the drawable. All interpolation, upscaling, grading, recording, compare, HDR and legacy controls are deleted. The HUD becomes an AppKit overlay fed by the existing renderer telemetry. Audio gains an app-level mixer volume.

**Tech Stack:** Swift 5.9, AppKit, Metal, VideoToolbox, AVAudioEngine.

**Spec:** `docs/superpowers/specs/2026-11-29-lean-native-settings-design.md`

## Global Constraints

- Fixed stream: 1920×1080, 60 fps, SDR, 8-bit `420v`.
- `CAMetalLayer.contentsGravity = .resizeAspect`; no app-side scaler.
- No HDR / PQ / 10-bit path.
- No frame generation, MetalFX, Neural, Lanczos, CAS, grade, compare, recorder.
- HUD changes apply immediately; no relaunch.
- Audio volume is app-level (`mainMixerNode.outputVolume`), never system volume.
- Delete the feature code, not only the controls.
- Preserve receive/decode offload, FEC/keyframe behavior and native drain policy.

## Review Focus

- Window resize/fullscreen: 16:9 content must stretch without distortion; non-16:9 windows may letterbox.
- HUD updates from the stats path must happen on the main thread; no layout-engine crash.
- Missing microphone/session must leave the audio row usable for stream volume.
- Settings fired before a live session must not crash.
- Removed CLI flags must not silently remain in README or tests.

---

### Task 1: Audio stream volume

**Files:**
- Modify: `Sources/PS5Stream/AudioPlayer.swift`
- Modify: `Sources/PS5Stream/StreamClient.swift`
- Modify: `Sources/PS5Stream/main.swift`
- Modify: `Sources/PS5Stream/SettingsPanel.swift`

**Interfaces:**
- Produces: `AudioPlayer.volume: Float` (clamped 0...1), `StreamClient.audioVolume: Float`.
- Produces: `SettingsPanel.audioVolume: (() -> Float?)?`, `SettingsPanel.setAudioVolume: ((Float) -> Void)?`.

- [ ] **Step 1:** Add `AudioPlayer.volume` backed by `mainMixerNode.outputVolume`; persist `audioVolume` default `1.0`.
- [ ] **Step 2:** Expose `StreamClient.audioVolume` and wire the panel closures in `main.swift`.
- [ ] **Step 3:** Replace the Audio row with a 0–100% stream-volume slider above the microphone checkbox.
- [ ] **Step 4:** Verify with a local file: slider changes loudness, microphone row still enables only for a live session.

### Task 2: Dynamic in-app HUD

**Files:**
- Create: `Sources/PS5Stream/HUDView.swift`
- Modify: `Sources/PS5Stream/Renderer.swift`
- Modify: `Sources/PS5Stream/SettingsPanel.swift`
- Modify: `Sources/PS5Stream/main.swift`

**Interfaces:**
- Produces: `HUDView.update(_ text: String)`, `HUDView.isHUDVisible`, `HUDView.hudAlpha`.
- Produces: `RenderView.onHUDText: ((String) -> Void)?`, `hudEnabled`, `hudOpacity`.
- Consumes: existing stats line in `RenderView.record()`.

- [ ] **Step 1:** Add `HUDView` (rounded dark panel, monospaced label, top-right).
- [ ] **Step 2:** Add `onHUDText` and compact HUD string in the 1 s stats path, dispatched to main.
- [ ] **Step 3:** `VideoContainer` owns the HUD and forwards `onHUDText`; layout uses safe-area insets.
- [ ] **Step 4:** Replace the Monitor row with HUD checkbox + opacity slider; apply immediately and persist.
- [ ] **Step 5:** Remove `MTL_HUD_ENABLED` / `MTL_HUD_OPACITY` setup and all “next launch” notes.

### Task 3: Fixed native renderer

**Files:**
- Modify: `Sources/PS5Stream/Renderer.swift`
- Modify: `Sources/PS5Stream/StreamClient.swift`
- Modify: `Sources/PS5Stream/HEVCDecoder.swift`
- Modify: `Sources/PS5Stream/main.swift`

**Interfaces:**
- Produces: fixed `prepare` path with 1920×1080 drawable, no target size/scaler.
- Consumes: `ArtifactCleaner.encode` on decoded planes, unchanged.

- [ ] **Step 1:** Delete Power, Upscale, ChromaFilter, InterpolationMode, PresentProbe, outputHeight, HDR boost, grade, compare, recorder, sharpness, chroma, deband, frame-latency and related properties/methods from `Renderer`.
- [ ] **Step 2:** Render `fmain` directly into the drawable; remove `presentF`, `rgbTexture`, `outputTexture`, MetalFX/CAS/neural/grade/compare/record paths.
- [ ] **Step 3:** Set drawable 1920×1080 and `contentsGravity = .resizeAspect`; keep only Artifact clean-up.
- [ ] **Step 4:** Make `HEVCDecoder` 8-bit 420v only; remove `tenBit`, HDR attachments and `StreamClient.hdr`.
- [ ] **Step 5:** Keep native `PresentationGate` and `NativeDrainPolicy`; delete `FrameInterpolator`/`FrameCadence` calls.

### Task 4: Lean settings panel and CLI

**Files:**
- Modify: `Sources/PS5Stream/SettingsPanel.swift`
- Modify: `Sources/PS5Stream/main.swift`
- Modify: `Sources/PS5Stream/Renderer.swift`

- [ ] **Step 1:** Rebuild the panel with exactly: Stream (`1080p60 · SDR`), Artifact clean-up, Monitor, Audio, Controller.
- [ ] **Step 2:** Remove all obsolete controls, handlers, notes, `ContentBadge` and refresh branches.
- [ ] **Step 3:** Remove `--hdr/--sdr/--resolution/--output-height/--upscaler/--interpolate/--chroma/--buffered/--compare/--look/--grade/--record/--present-probe/--display-sync/--frame-latency/--deband/--trace-latency`.
- [ ] **Step 4:** Remove obsolete key shortcuts (`E`, `U`, `I`, `H`, `C`, `L`, `G`, `R`, `K`); keep `D`, `V`, `S`.

### Task 5: Delete dead code and tests

**Files:**
- Delete: `Sources/PS5Stream/{EnhancedLook,FSRCNNXFast,FSRCNNXHQ,FrameCadence,FrameInterpolator,NeuralGrade,NeuralGradeWeights,NeuralUpscaler,PowerSource,Recorder}.swift`
- Delete: generation-only files under `Sources/FramePlanning` and their tests; keep `PresentationGate`, `DecodeInboxPolicy`, `NativeDrainPolicy` and their tests.
- Modify: `Package.swift`, `README.md`.

- [ ] **Step 1:** Delete the listed files and tests.
- [ ] **Step 2:** Remove `FramePlanning` generation files; keep the three native policies.
- [ ] **Step 3:** `rg` for removed types; fix every reference.
- [ ] **Step 4:** Update README to the five-row product and dynamic HUD/audio volume.

### Task 6: Verification

- [ ] `git diff --check`
- [ ] `swift build -c release`
- [ ] Focused tests for the remaining policies
- [ ] `Tools/make-app.sh`
- [ ] Local file playback: `shown 60, skipped 0`; resizing keeps 16:9; HUD toggle/opacity immediate; audio slider changes loudness
- [ ] Real console sanity: native 60, clean-up on, HUD live
- [ ] Commit after explicit approval

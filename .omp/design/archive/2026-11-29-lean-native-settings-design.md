# Lean native settings and renderer — design

Date: 2026-11-29 · Status: proposed (waiting for approval) · Baseline `bf0c647`

## Intent

The renderer has been reduced to a native 1080p60 SDR stream, but the settings panel and most of the renderer still expose the old experimental surface: Power, Upscaler, Output, Motion, Picture, AI grade, Enhanced look, HDR boost, Compare, Sharpness, Chroma, recording and frame generation. Those controls no longer describe the product and keep dead paths alive.

The refactor leaves only the native baseline, the calibrated Artifact clean-up, an in-app performance HUD, audio (stream volume + microphone) and controller vibration.

## Goals

- One fixed presentation path: decoded 1080p60 SDR → colour conversion → Artifact clean-up → 1920×1080 drawable, aspect-fit stretched to the window.
- Settings panel contains only Stream readout, Artifact clean-up, Monitor, Audio and Controller.
- Stream volume is adjustable in-app, like chiaki-ng, without changing macOS system volume.
- Remove the code behind removed controls; no hidden flags or dead feature switches.
- Keep the native baseline stable: `shown 60 fps, skipped 0`; no regression in latency or GPU work.

## Non-goals

- No HDR/HDR10 path in this refactor.
- No frame generation, interpolation, neural upscaling, MetalFX, CAS, grading, split-screen compare or recording.
- No change to the receive/decode offload, FEC/keyframe handling or presentation pacing.
- No visual redesign beyond the reduced panel.

## Anti-goals

- Hiding controls while leaving the old code compiled.
- Reintroducing a user-selectable scaler or output mode.
- Changing clean-up, colour transfer or HDR in the same commit.

## Approaches considered

1. **UI-only prune** — hide unusable controls, keep code. Small patch, but fails the cleanup requirement and leaves dead paths.
2. **Full prune** — delete the feature code and keep one native path. Larger diff, but the resulting code matches the product. **Chosen.**
3. **Rewrite the renderer from scratch** — cleanest theoretically, but throws away the validated receive/decode/present work. Rejected.

## Decisions

### Presentation

- Decode requests 8-bit `420v` SDR only; no HDR request, no PQ path, no highlight boost.
- Render at the stream's native 1920×1080 into a 1920×1080 drawable.
- `CAMetalLayer.contentsGravity = .resizeAspect`; the compositor performs the aspect-preserving stretch to the window. No app-side MetalFX / Lanczos / CAS / bilinear selector.
- Window remains resizable and fullscreen-capable; no 1:1 pixel lock.

### Settings panel

Keep:

| Row | Control |
|---|---|
| Stream | static `1080p60 · SDR` readout |
| Artifact clean-up | checkbox, SDR only |
| Monitor | In-app HUD checkbox + opacity slider; both apply immediately |
| Audio | stream volume slider 0–100%; microphone checkbox |
| Controller | vibration slider 0–100% |

Remove: Power, Upscaler, Output, Motion, Picture (AI grade, Enhanced look, HDR boost, deband, Compare), AI strength, Sharpness, Colour/chroma, Recording, and their notes.

### Audio

- `AudioPlayer` gets `volume: Float` applied to `mainMixerNode.outputVolume`.
- Persist as `audioVolume`, default `1.0`.
- SettingsPanel gets `audioVolume: (() -> Float?)` and `setAudioVolume` closures, wired through `StreamClient`.
- Microphone stays a toggle; no mic gain in this pass.

### Dynamic HUD

Apple's Metal Performance HUD is launch-scoped: `MTL_HUD_ENABLED` / `MTL_HUD_OPACITY`
(and the `MetalHUDForceEnabled` default) are read when the process/device is set up;
there is no public runtime toggle, and rebuilding the device/layer to apply one would
stall playback. It therefore cannot satisfy the dynamic requirement.

- Replace it with an AppKit overlay above the video: `HUDView` with a compact label.
- Feed it the same renderer telemetry already used for the window title: FPS, GPU ms,
  present gap, latency p50/p95, drop counters and network rate.
- `hudEnabled` and `hudOpacity` are persisted defaults; the checkbox and slider mutate
  the overlay directly on the main thread. No relaunch.
- Remove all `MTL_HUD_*` environment setup and the "next launch" note.
- `--hud`, `--no-hud` and `--hud-opacity` control the in-app HUD only.

### CLI and diagnostics

- Keep: `--host`, `--file`, `--windowed`, `--screen`, `--no-dualsense`, `--bitrate`, `--seconds`, `--on-quit`, `--hud`, `--no-hud`, `--hud-opacity`, `--dump-frame`.
- Remove: `--hdr`, `--sdr`, `--resolution`, `--output-height`, `--upscaler`, `--interpolate`, `--chroma`, `--buffered`, `--compare`, `--look`, `--grade`, `--record`, `--present-probe`, `--display-sync`, `--frame-latency`, `--deband`, `--trace-latency`.

### Code to remove

- `FrameInterpolator`, `FrameCadence`, `PowerSource`, `NeuralUpscaler`, `FSRCNNXFast`, `FSRCNNXHQ`, `NeuralGrade`, `NeuralGradeWeights`, `EnhancedLook`, `Recorder`.
- Renderer: power/upscale/output/interpolation/compare/grade/sharpness/chroma/HDR/deband/recording code and their enums.
- `FramePlanning`: keep only `PresentationGate`, `DecodeInboxPolicy`, `NativeDrainPolicy`; remove generation planners, cooldown, pair scheduler, placement, scene classification, discontinuity and their tests.
- SettingsPanel: all removed controls and handlers.
- main.swift: removed options and key shortcuts.

### Tests

- Remove generation-unit tests that no longer describe a product behavior.
- Keep native drain/presentation/decoder-inbox tests.
- Add an `AudioPlayer` volume test if the API can be tested without an output device; otherwise verify with a local file and the settings panel.
- Final verification: build, focused tests, local file playback `shown 60 / skipped 0`, panel AX inspection, audio volume A/B, real-console sanity.

## Constraints

- Single commit or a small ordered series; do not mix colour-transfer changes.
- Preserve the receive/decode offload and FEC/keyframe behavior.
- The running app must be rebuilt and relaunched after the refactor.

## Acceptance

- Settings panel shows only the five rows above.
- No removed CLI flag or key shortcut remains.
- `rg` finds no references to removed types except in `docs/` history.
- Native playback holds `shown 60, skipped 0`; Artifact clean-up remains effective on SDR.
- Audio slider changes stream loudness without touching system volume; microphone toggle still works.
- Controller vibration slider still persists and changes haptics.

## Open items for the builder

- Exact file-by-file deletion order and Package.swift changes.
- Whether `FrameDump` stays as a hidden diagnostic (yes in this design).
- How to verify audio volume without a live console (local file route).

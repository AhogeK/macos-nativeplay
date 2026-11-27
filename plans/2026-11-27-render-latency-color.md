# Render Latency, Frame Generation and Colour Accuracy Implementation Plan

Date: 2026-11-27 · Status: completed
> **Superseded in part (same day):** measurement showed 1080p interpolation cannot sustain 90 fps and the 3:2 cadence looked unstable, so 90 fps was removed from the product. The shipped modes are Off / 60 / 120: 60 generates one full-resolution frame for a 30 fps source (1080p measured ~15 ms, inside the 33 ms budget), 120 additionally generates for 60 fps sources. The earlier 720p in-between path was removed because every other frame was soft; both real and generated frames now use the same upscaler. The 90 fps sections below are the historical design record; the final code and README follow Off / 60 / 120.

> **For agentic workers:** use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. No commit is authorized; each task ends at a green build, not a commit.

**Goal:** Make PS5Stream's picture sharper and more colour-accurate, add a 90 fps interpolation mode with lower queue latency than 120 fps, and make the latency measurable instead of subjective.

**Architecture:** The renderer keeps one decoded-frame queue in front of `CADisplayLink`. Interpolation becomes a three-state mode (`off`, `90`, `120`) with 90 available only in the existing Max power mode; 90 uses one generated frame per two 60 fps frames or two generated frames per 30 fps frame. The queue cap drops from the current interpolation-time six frames to mode-specific three-to-five frames, with queue depth and submit-to-ready latency reported in the stats line. Colour accuracy comes from tagging the SDR layer as BT.709 instead of sRGB, sharpening luma only (so chroma is never pushed into fringes), and exposing a soft/balanced/sharp chroma reconstruction filter.

**Tech stack:** Swift 5.9, AppKit, Metal, MetalFX, VideoToolbox low-latency frame interpolation (macOS 26+), CoreVideo. No new dependencies, no new targets, no test target exists.

**Spec:** This plan is both the spec and the implementation plan; it supersedes the earlier 90 fps proposal in conversation. The working tree already contains the previous uncommitted work (DualSense zeroing, SDR default, 100 Mbps default, fullscreen default, sharpness 0.5, 16-tap chroma, CAS, contentsScale sync); this plan builds on it and does not revert it.

## Global Constraints

- macOS 26.0 deployment target (`Package.swift`); `VTLowLatencyFrameInterpolationConfiguration` is macOS 26+.
- No new package dependencies, no new files beyond this plan, no changes to `vendor/chiaki-ng` or `Tools/build-chiaki.sh`.
- SDR remains the default; HDR remains opt-in via `--hdr`.
- Bitrate default remains `100000`; DualSense default remains on; fullscreen default remains on; `--windowed` and `--no-dualsense` remain.
- Do not rerun `Tools/build-chiaki.sh` as part of verification: its OpenSSL 3 object ordering currently produces undefined `_OPENSSL_sk_set_*_thunks`; the existing `libchiaki.a` is already repaired locally.
- No git write, commit, push or history rewrite is authorized.

## Decisions

1. **Interpolation mode is an enum, not a Bool.** `InterpolationMode` has `.off`, `.fps90 = "90"`, `.fps120 = "120"`; display names `Off`, `90 fps`, `120 fps`. Persist `interpolateMode` as the raw value.
2. **Default is 90 fps, Max only.** New installs and existing `interpolate=true` users get `.fps90`; `interpolate=false` migrates to `.off`. `interpolating` stays gated by `power == .max`, so Balanced and Cool remain the low-latency 60 fps modes. 120 remains selectable for maximum smoothness.
3. **`I` cycles Off → 90 → 120 → Off.** The settings panel uses a popup, not a checkbox, and still notes "Only runs in Max".
4. **90 fps cadence.** 60 fps source: alternate one generated frame (`phase 0.5`) and no generated frame, emitting real, generated, real, real, generated, real… (3:2 on a 120 Hz panel). 30 fps source: drop repeats and emit phases `1/3, 2/3` before each unique real frame, giving a clean 90. 120 keeps `0.5` and `0.25/0.5/0.75`.
5. **Queue caps.** No interpolation: 2 frames. 90 fps: 3 frames for a 60 fps source, 4 for a 30 fps source. 120 fps: 3 frames for 60 fps, 5 for 30 fps. `--buffered` restores the old six-frame interpolation cap for unstable Wi-Fi. These caps are latency guards, not correctness limits; the queue may still drop the oldest frame.
6. **Latency is measured, not inferred.** Attach `CACurrentMediaTime()` to every queued frame at `submit`; report p50 and p95 submit-to-ready milliseconds plus peak queue depth in the per-second stats line. This is a proxy for submit-to-present (it includes render readiness, not the display's final scanout), and the README must say so.
7. **SDR colour is BT.709.** `configureLayer` uses `CGColorSpace.itur_709` for SDR; HDR stays `itur_2100_PQ` with `CAEDRMetadata.hdr10`. The layer tag is the only SDR transfer declaration in the app, so this is the correct place.
8. **Sharpening is luma-only.** CAS computes Rec.709 luma, sharpens Y against the 4-neighbour luma blur, clamps to the neighbours' luma range, then adds the luma delta uniformly to RGB. This preserves chroma and avoids the coloured fringes the current per-channel version can create.
9. **Chroma reconstruction is selectable.** `soft` = 4-tap bilinear (most faithful), `balanced` = 16-tap Catmull-Rom (current default), `sharp` = 16-tap Lanczos2 (more bite, some ringing). Default `balanced`; persist `chromaFilter`.
10. **Deferred, not default:** native `VTLowLatencySuperResolutionScaler` (1280×1280 max, cannot ingest 1080p), `VTSuperResolutionScaler` 4x (model download, 4x cost, unverified 60 fps), MetalFX as default (softer), Core ML/Metal 4 ML port (same network, no quality gain), libplacebo port, `MTLFXFrameInterpolator` (needs depth/motion).

## Affected Files

- `Sources/PS5Stream/FrameInterpolator.swift` — `InterpolationMode` enum, 90 fps phase selection, alternating 60 fps generation, reset on cadence change.
- `Sources/PS5Stream/Renderer.swift` — mode storage/migration, `interpolating` gate, queue caps and latency stats, SDR 709 layer, chroma filter modes, luma-only CAS, HUD/title text, key handling.
- `Sources/PS5Stream/SettingsPanel.swift` — Motion popup, Chroma popup, dynamic power note.
- `Sources/PS5Stream/main.swift` — `--interpolate`, `--chroma`, `--buffered`, usage/key comments, apply CLI overrides after view creation.
- `README.md` — settings, keys, CLI options, window title/latency explanation, 90 fps tradeoffs.
- `plans/2026-11-27-render-latency-color.md` — this plan.

## Implementation Steps

### Task 1: Interpolation mode and 90 fps cadence

**Files:** `Sources/PS5Stream/FrameInterpolator.swift`, `Sources/PS5Stream/Renderer.swift`

**Interfaces:**
- Produces `enum InterpolationMode: String, CaseIterable { case off, fps90 = "90", fps120 = "120" }` with `var displayName: String`.
- Produces `FrameInterpolator.push(_:repeatFrame:halfRate:mode:emit:)`; `emit` still runs on the interpolator queue.
- Produces `RenderView.interpolationMode`, `setInterpolation(_:)`, `interpolationEnabled` removed or replaced; `interpolating` remains the “actually running” property.

- [ ] Add `InterpolationMode` in `FrameInterpolator.swift` (top level, before `FrameInterpolator`) with `displayName` and `next` cycle order.
- [ ] Replace the `halfRate ? [0.25,0.5,0.75] : [0.5]` decision with a mode-and-cadence function: off → `[]`; 90 + halfRate → `[1/3, 2/3]`; 90 + 60 fps → alternating `[0.5]` / `[]`; 120 + halfRate → `[0.25,0.5,0.75]`; 120 + 60 fps → `[0.5]`.
- [ ] Keep dropping repeat frames for halfRate; emit the real frame after the generated frames. When phases are empty, emit immediately without creating a VT session.
- [ ] Reset the 90 fps alternation when `halfRate` changes or after `reset()`, so a cadence transition cannot emit an extra in-between.
- [ ] In `Renderer`, replace the Bool `interpolationWanted` with `interpolationMode`; migrate old `interpolate` Bool (`true` → 90, `false` → off) and default new installs to 90; persist `interpolateMode`.
- [ ] `interpolating` = mode != off && `FrameInterpolator.isSupported` && `power == .max`; keep `wasInterpolating` reset behavior.
- [ ] `I` cycles the mode; `setInterpolation(_:)` prints the mode and persists it.
- [ ] Update the title/HUD cadence label to `30->90`/`60->90`/`30->120`/`60->120` and the interpolation milliseconds.

### Task 2: Queue caps and latency accounting

**Files:** `Sources/PS5Stream/Renderer.swift`

**Interfaces:**
- Produces private `struct QueuedFrame { let buffer: CVPixelBuffer; let submittedAt: CFTimeInterval }`.
- Produces `enqueue(_:submittedAt:)`, `queueLimit: Int`, `setBuffered(_:)`.
- Produces stats fields for `latency p50`, `latency p95`, `queue peak`.

- [ ] Replace `pending: [CVPixelBuffer]` with `pending: [QueuedFrame]`; update every insert/remove site (`tick`, `enqueue`, drawable-refused reinsertion).
- [ ] Capture `CACurrentMediaTime()` in `submit` and pass it through both direct enqueue and the interpolator emit closure (generated frames inherit the source frame's timestamp).
- [ ] Add `buffered` (default false), `setBuffered`, and `queueLimit`: 2 without interpolation; 90 → 3/4; 120 → 3/5 for 60/30 fps; `buffered` → 6 while interpolating.
- [ ] Change the `if pending.count > ...` drop to a `while` drop so a four-frame group cannot exceed the cap by more than one frame.
- [ ] Track peak queue depth in `enqueue` under `lock`; reset it with the other per-second counters.
- [ ] Record submit-to-ready latency in the command-buffer completion path (or immediately after `present`) and keep samples until the per-second stats reset. Compute p50/p95 by sorting the samples; no new dependency.
- [ ] Add `| latency p50 24 ms p95 41 ms | queue peak 4` to the title/log stats line; keep the existing GPU, fps and network fields.
- [ ] When no drawable is available, put the `QueuedFrame` back at index 0 so its original timestamp is preserved.

### Task 3: Colour-accurate SDR, luma-only CAS, chroma filter

**Files:** `Sources/PS5Stream/Renderer.swift`, `Sources/PS5Stream/SettingsPanel.swift`, `Sources/PS5Stream/main.swift`

**Interfaces:**
- Produces `enum ChromaFilter: String, CaseIterable { case soft, balanced, sharp }` with `displayName`.
- Produces `RenderView.chromaFilter`, `setChromaFilter(_:)`.
- Produces `Uniforms.chroma` (a `simd_float4`; `.x` selects the filter) so fragment and shader layouts stay 16-byte aligned.

- [ ] Change the SDR layer colour space from `CGColorSpace.sRGB` to `CGColorSpace.itur_709`, with sRGB fallback only if the 709 color space is unavailable; leave HDR unchanged.
- [ ] Replace `sampleChroma`'s fixed Catmull-Rom body with a mode switch: soft bilinear (4 reads), balanced Catmull-Rom (16 reads), sharp Lanczos2 (16 reads); clamp coordinates; normalize weights.
- [ ] Add `chroma` to `Uniforms` and set it in `describe` from the current `chromaFilter`; update the MSL struct to match exactly.
- [ ] Rewrite `cas` to luma-only: `float3 yw = float3(0.2126, 0.7152, 0.0722); float y = dot(c, yw); float yb = dot(blur, yw);` clamp `y + (y - yb) * strength * 2` to the neighbour luma range, then add `(newY - y)` to RGB and clamp to 0…1. Update the comment.
- [ ] Add `setChromaFilter`, persist `chromaFilter`, print the choice; default balanced.
- [ ] Settings panel: replace the interpolation checkbox with a Motion popup; add a Colour row with a Chroma popup; make the Max power note say “Neural HQ + 90 fps frame generation” or “Neural HQ + 120 fps frame generation”, and “Neural HQ, 60 fps” when off.
- [ ] CLI: parse `--interpolate 90|120|off`, `--chroma soft|balanced|sharp`, `--buffered`; apply them to the view after creation and before `startStream`/`FileSource`.
- [ ] Update `main.swift` usage and key comment; update `README.md` settings, keys, CLI options, window-title latency paragraph, and the 90 fps tradeoff explanation.

### Task 4: Verification

- [ ] `swift build` after the last edit; expected `Build complete!` with only the known libnghttp2/libevent deployment warnings.
- [ ] `Tools/make-app.sh`; expected app bundle `build/PS5Stream.app` with the pinned executable UUID and no new signing errors.
- [ ] Generate a short 1920×1080 60 fps HEVC clip in `/tmp`; run `build/PS5Stream.app/Contents/MacOS/PS5Stream --file <clip> --interpolate 90 --windowed --verbose`. Expected: `interpolation: on`, `60->90`, generated frames near 30/s, `latency p50/p95` and `queue peak` present, no crash.
- [ ] Run the same clip with `--interpolate 120` and `--interpolate off`; expected: 120 shows ~60 generated/s, off shows 0 generated and queue cap 2.
- [ ] Generate a 30 fps clip (or a 60 fps clip with every picture repeated) and run 90/120; expected 90 shows two generated frames per unique frame and 120 shows three.
- [ ] Press `I` three times in a live window; expected log order 90 → 120 → off, and the title/HUD reflects it.
- [ ] Take one screenshot of the settings panel showing Motion and Chroma; verify SDR path still renders (colour bars or a synthetic clip) without shader compile errors or black output.
- [ ] `git diff --check`; expected clean. Do not commit.
- [ ] Remove `/tmp` clips, logs, screenshots and any test process; leave no PS5Stream running.

## Dependencies

- Existing `build/PS5Stream.app` workflow and repaired `vendor/chiaki-ng/build/lib/libchiaki.a`.
- No new frameworks: MetalFX, VideoToolbox and CoreVideo are already imported.
- For the file-playback test, `ffmpeg` must be available (it was used earlier to generate `/tmp/ps5test.mp4`); if absent, use `avconvert` or skip only the frame-rate matrix and state why.

## Success Criteria

- `swift build` and `Tools/make-app.sh` pass after the last edit.
- 90 fps mode produces ≈30 generated frames/s from a 60 fps source and ≈60 generated frames/s from a 30 fps source, with no crash and no runaway queue.
- 120 fps mode is unchanged in cadence from the current build; off produces no generated frames.
- Stats line contains p50/p95 latency and queue peak; the queue cap matches the mode and `--buffered` restores 6.
- SDR output is tagged BT.709; luma-only CAS compiles and runs; soft/balanced/sharp all render without shader errors.
- Settings panel and CLI expose the same three interpolation states and three chroma filters; README matches.
- No new processes, clips or logs remain; no git write.

## Risks and Rollback

- **3:2 cadence at 90** is inherent; if it looks worse than 120, switch to 120 or off. No code rollback needed.
- **Lower queue caps can drop frames on Wi-Fi.** `--buffered` restores the old six-frame cap; if drops persist, raise caps by one rather than removing the latency guard.
- **BT.709 tag may shift SDR appearance** on a calibrated display; if it looks wrong, compare with `CGColorSpace.sRGB` and keep the measured better one. The change is one line.
- **Lanczos2 chroma can ring** on synthetic edges; default is balanced, and soft is one click away.
- **90 fps generated frames use the fast network** (existing behavior); if sharpness drops too much, the optional follow-up is HQ on generated frames in Max, not part of this plan.
- **Rollback:** all changes are in the five files above; no migrations destroy data. Old `interpolate` Bool is read only when `interpolateMode` is absent; restoring the old build restores the old default.

## Out of Scope

- Native VideoToolbox super-resolution, MetalFX temporal/frame interpolation, Core ML/Metal 4 ML inference, libplacebo, 1440p/4K stream requests, controller latency tuning, audio-delay compensation, and any change to the vibration fix from the previous session.

## Outcome (2026-11-27)

- Implemented `InterpolationMode` Off/60/120 (default 60; 60 in Balanced/Max, 120 Max-only), `ChromaFilter` soft/balanced/sharp, mode-specific queue caps with `--buffered`, and submit-to-ready p50/p95 plus queue peak in the stats line. `swift build` and `Tools/make-app.sh` pass.
- Added CAS ping-pong after a live flicker report: the old kernel read and wrote the same `read_write` texture, so neighbouring threads could sharpen from partially sharpened pixels. `cas` now reads the scaler output and writes a separate `sharpenTexture`; the rest of the pass chain uses that texture.
- 30-in-60 at 1080p initially measured 68–92 ms per pair with three phases (too slow for 90). After 90 was removed, a single full-resolution phase measured **14.6–18.5 ms** per in-between, inside the 33 ms 30 fps budget. An interim 720p model was removed: it made every generated frame soft and caused the reported sharp/soft alternation.
- SDR is tagged BT.709, CAS is luma-only, and the DualSense haptic envelope now uses chiaki-ng's scale and the current firmware rumble path. The settings item is now labelled "HDR boost (HDR stream only)" so a checked box is not mistaken for the stream HDR switch. No git write was made.
- The interim 720p path also produced a split frame (left half game, right half green) because `vImageScale_Planar8` wrote only half of each CbCr row; `vImageScale_CbCr8` fixed it, but the whole path was then removed in favour of full-resolution in-betweens.

## Final shipped behavior (2026-11-27, after measurement)

- 90 fps was removed. The shipped modes are **Off / 60 / 120**, default **60**. 60 generates one **full-resolution 1080p** frame at phase 0.5 for a 30 fps source; a native 60 fps source is emitted untouched, with no interpolation cost. 120 remains optional and Max-only, and falls back to 60 when three full-resolution phases exceed the budget.
- The settings panel now reflects reality: the Upscaler popup is selected from the saved scaler instead of staying on Neural HQ; the status line shows `SDR/HDR stream · <active scaler> running`; the power note no longer claims a scaler that the user did not select; HDR boost is hidden and disabled on SDR; motion notes describe the mode that is actually running.
- Earlier 3022×1700 measurements with the two-frame cap: native 60 fps **60 shown, GPU ~12 ms, p50 19 ms, queue peak 1**; 30 fps **60 shown, p50 44–60 ms, queue peak 2**. A live 4112×2312 log then showed 30 fps gameplay at `in 36–44` while the game delivered 28–30, i.e. the two-frame cap was discarding generated frames before display. The 60 fps half-rate cap is now **3** (generated/real pair plus the next arrival); native 60 uses **1**. This trades up to one display interval of latency for a steady 60 rather than 30–45 fps stutter.
- At 13:28:16 the stats line stopped while the process stayed alive; `sample` showed the main thread idle in the AppKit run loop, and the preceding lines had `game 1 fps, in 1–5 fps, net 135.7 Mbit/s` with zero lost/decode errors. That is an upstream content/network stall or window occlusion pausing the display link, not a renderer lock; the current build adds no blocking wait in the render path.
- The remaining judder came from cadence flapping and over-generation, not from 720p alone: a 30 fps game measured 23–37 fps unique frames, the detector alternated between 30 and 60 every second, and every non-repeat picture produced an in-between, so the output reached 64–74 fps and overflowed the queue. `FrameCadence` now requires two consecutive 30 fps windows and then **latches 30 fps for the rest of the stream**; a 30 fps game's 60 fps menu is decimated to 30 unique + 30 generated, so entering or leaving a menu cannot reset interpolation or flash. `FrameInterpolator` generates only enough in-betweens to reach 60. Generated frames are dropped before real frames when the queue is full. A 30→60→30 file ran at `shown 60`, `skipped 0`, `p50 36 ms`, with one `cadence: 30` line and no `cadence: 60` line. At 4112x2312 the live build measured `p50 46–66 ms p95 55–72 ms`, `decode 1.3–3.3 ms`, network RTT 2.1 ms; the app-side chain feeds the controller state to chiaki immediately, with no polling.


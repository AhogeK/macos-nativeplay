# Plan: Mac Veyra-Class Remote Play Roadmap
Date: 2026-11-28 · Status: approved for Slice 0; later slices proposed

## Objective

Turn `PS5Stream` into a Mac-native, Veyra-class remote-play client: sharper image, lower latency, correct SDR/HDR display behaviour, stable motion, and honest telemetry. The target is the *contracts and engineering discipline* of Veyra, not a literal port of its GPL/AGPL code or its generic local-player assumptions.

This plan covers PS5 Remote Play first. Local file/capture sources are test harnesses only.

## Scope

In scope:
- Present-path diagnosis and minimum-risk latency reduction.
- SDR and HDR10 (PQ) correctness on built-in XDR and external displays.
- Lightweight internal boundaries: decode, scale/color, present, telemetry, reset.
- Stable Native and 30→60 motion modes.
- Quality/latency experiments for spatial upscaling and temporal interpolation.
- UI/UX around effective content resolution, scaler, and monitoring.
- Continuous research cadence for Apple graphics and upstream Veyra ideas.

Explicitly out of scope unless the product direction changes:
- Generic video-player features: seek, pause, subtitle tracks, HLG.
- Copying Veyra, Moonlight, or chiaki-ng source code into this repository.
- Engine-side Reflex/DLSS/Frame Warp equivalents: PS5 stream exposes only composed frames.
- Direct-to-display as a blocking goal; a clean Metal control app was also `Composited`.
- Fake 90/120 fps modes. Current generation is only 30→60.

## Baseline

- Committed baseline: `95ff2ed` (`fix: align settings rows and wrap content notes`).
- Working tree also contains uncommitted, already-built changes:
  - Native/30→60-only generation; fake 90/120 removed.
  - `FrameInterpolator` 100 ms bounded `done.wait()` plus session drop/retry.
  - Present options reduced to 1 or 2 frames.
  - `target-lead` / `pres-lag` trace.
  - Display-aware first-launch defaults.
  - Controller event coalescing on a serial queue and 250 Hz timer flush.
  - Frame-gap logging with input age and queue state.
- Slice 0 is authorized. Later slices require their gates to pass before implementation; this plan does not authorize them implicitly.

## Current State

- Pipeline: decode → optional VT 30→60 interpolation on 1080p pixel buffers → enqueue → scale/color and grades (MetalFX / Lanczos / Neural) → final render pass into `CAMetalLayer` → WindowServer compositor. Code already follows this order; the earlier plan diagram was wrong.
- Present path: `Sources/PS5Stream/Renderer.swift:1129` calls `cb.present(drawable)`. It does **not** call `cb.present(drawable, atTime:)`.
- `CAMetalDisplayLink.preferredFrameLatency` is exposed as 1 or 2. On real stream:
  - `target-lead` ≈ 16.63 ms (two 120 Hz intervals).
  - `pres-lag` ≈ 8.33 ms (one 120 Hz interval).
  - `sub-pres` ≈ 24.8 ms total.
  - `cad-tick` dropped to ~1 ms with `CAMetalDisplayLink`, but `sub-pres` did not improve.
- First-launch display heuristic: `Sources/PS5Stream/main.swift:217-232` computes `frame.height * backingScaleFactor` and checks `>=2000` before `>=1300`; built-in XDR `1329×2=2658` → 2160p, 3440×1440@1× → 1440p, 1920×1080@1× → native.
- This is a **backing short edge** heuristic, not the panel's physical short edge: macOS display scaling changes `frame` and can misclassify a scaled HiDPI display. Keep it as the S0 baseline; query CoreGraphics native display modes in S2.2.
- 1440p scaler is configuration-dependent:
  - First launch with no saved setting picks 1440p on a ≥1300 backing-pixel display and selects MetalFX.
  - Neural HQ/Fast cannot apply at 1.33×; with a Neural selection at 1440p the effect scaler is Lanczos.
  - The UI must expose the effective scaler instead of implying all scalers apply at every target.
- Local VT probe:
  - `VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors = [1.5, 2.0, 4.0]`.
  - `maximumDimension`: 1.5× = 1280, 2× = 960, 4× = 480; `maximumDimensions = 1280×1280`.
  - Therefore low-latency VT SR at 2× cannot accept 1920×1080 on this machine.
- Measured clean real-stream baselines:
  - Native 1080p: GPU 1.5–2.0 ms, `dec-pres` p50 26–31 ms, p95 29–33 ms.
  - 2160p Neural HQ: GPU 11.5–13.1 ms, ~12 ms in a clean run.
  - 2160p Neural fast: GPU 6.2–6.6 ms, 55–60 shown.
  - 2160p MetalFX: GPU initially 2.8–3.0 ms, later 4.1–4.6 ms; difference still needs attribution.
  - 1440p: GPU 2.4–3.0 ms when using a lightweight path.
- Long 171 s render gap and active-operation stutter were observed. Current bounded interpolation wait and input coalescing are candidates; real-controller verification remains open.

## Verified Facts

1. `cb.present(drawable)` is used; no explicit presentation timestamp is passed.
2. `target-lead` and `pres-lag` align exactly to 2 and 1 intervals at 120 Hz. These are application-visible presentation scheduling numbers, not full scanout latency.
3. `afterMinimumDuration:` can only add a lower bound before presentation; it cannot move `target-lead` earlier.
4. Veyra is GPL-3.0, Moonlight GPL-3.0, chiaki-ng AGPL-3.0. Use ideas/contracts only.
5. Veyra's game motion/depth/guidance assumptions do not apply to closed PS5 video. Game HUD and subtitles are encoded in the stream; local UI placement cannot fix their ghosting.
6. VT low-latency interpolation uses source + previous frame and supports at most 2× spatial plus one generated frame. It is not a general 4× or 120 fps solution.
7. Apple MetalFX frame interpolation needs motion, depth, UI texture, camera matrices and jitter; it is designed for game renderers, not decoded video.
8. A clean borderless Metal control app with `.bgra8Unorm`, `framebufferOnly=true`, three drawables and no subviews still showed `Composited`. Direct-to-display is not a PS5Stream-only configuration bug in this desktop environment.
9. The ContentBadge is a native subview. Maintainer decision: hidden by default; no native subview is present in compositor-exempt tests unless explicitly enabled.
10. `FrameInterpolator` now times out after 100 ms; this prevents an unbounded VT wait but is not yet proven to eliminate real-controller stutter.

## Assumptions

- PS5 Remote Play supplies composed video only; no depth, motion vectors, camera matrices, UI buffers, or engine hooks.
- The stream is live: no seek or pause semantics are needed for the product path.
- HDR input is HDR10 PQ only. HLG is not exposed by this stream in the current product path.
- Native means the stream's own resolution, normally 1920×1080, regardless of drawable size.
- 2160p is a `3840×2160` content target; on the internal XDR panel it is resampled into the `4112×2312` 16:9 viewport. It is neither 1:1 nor guaranteed sharper; any perceived gain must be verified by A/B in S3.1.
- 1440p is primarily useful for a 1440p external display or power/GPU reduction; it stays visible in the menu so comparisons and hot-plug scenarios are coherent.
- Present-path numbers are software timestamps. They must not be labelled as click-to-photon or glass-to-glass latency.

## Decision Ledger

| ID | Decision | Status | Rationale |
|---|---|---|---|
| D1 | First launch: 2160p MetalFX on Retina/high-DPI, 1440p on 1440p external, Native on 1080p | Accepted as baseline | Avoids Native 1080p softness on XDR while keeping external displays sensible. |
| D2 | Color: Auto + reference-like source intent; soft roll-off to EDR headroom; optional brightness/highlight preference | Accepted as S1 design direction | Fidelity first, with user control for dark/non-XDR displays; validation decides final defaults. |
| D3 | Do not block on Direct-to-display; close it after minimal control evidence | Accepted for this cycle | Clean Metal control also composited; app-side tweaks have low expected value. |
| D4 | Motion 30→60 is opt-in and default off | Accepted | Structural latency floor plus active-operation judder risk. |
| D5 | Keep 1440p visible in the manual menu | Accepted | Auto default is enough; manual option remains available for external displays. |
| D6 | Present is 1 or 2 frames only; 3 removed | Accepted; code already updated | No evidence 3 helps; more queueing can add latency. |
| D7 | ContentBadge hidden by default; show via settings/hotkey; Metal-render only if always-on monitoring is required | Accepted | Avoids遮挡 and subview interference. |
| D8 | GPTK present-thread is not a Phase 0 implementation target | Accepted | First prove whether a simpler present path changes `target-lead`/`dec-pres`. |
| D9 | Slice 0 is authorized: S0.1 → clean baseline commit → S0.2 probe; later slices need separate authorization | Approved | Keeps the approved work bounded while preserving review gates for architecture and display changes. |

## Target Architecture

```mermaid
flowchart LR
    A[PS5 stream / file test source] --> B[Decode + timestamp]
    B --> C[Optional motion 30→60<br/>1080p CVPixelBuffer, opt-in]
    C --> D[Scale + color<br/>MetalFX / Lanczos / native]
    D --> E[Final render pass<br/>+ EDR headroom mapping]
    E --> F[Presentation<br/>CAMetalDisplayLink or probe path]
    F --> G[WindowServer<br/>compositor]
    C --> H[Telemetry<br/>decode / GPU / present / gaps]
    D --> H
    F --> H
    I[Epoch reset<br/>source / resolution / device] --> B
    I --> C
    I --> D
```

Rules:
- Keep ownership and reset epochs explicit. Reset decode history, interpolation history, and scaler state together on source change, resolution change, device change, or interpolation toggle.
- Report times by stage: decode arrival, GPU command buffer work, present submission, presented/composited. Never sum them into a fabricated end-to-end number.
- Do not build Veyra's 7-slot generic graph, seek/pause machinery, subtitle path, or multi-source abstraction yet.
- Metadata/Badge stays out of the Metal pipeline unless always-on monitoring is explicitly enabled.

## Slice 0 — Stop Bleeding and Probe Presentation

Timebox: 2–3 days. Highest certainty, lowest scope.

### S0.1 Verify baseline and stop input/VT stalls
Files: `Sources/PS5Stream/Input.swift`, `Sources/PS5Stream/FrameInterpolator.swift`, `Sources/PS5Stream/Renderer.swift`.
Steps:
1. Add an ordered button-edge queue for GameController: button press/release edges publish immediately in order; analog state may stay coalesced at 250 Hz.
2. Build and launch a current bundle against the real PS5.
3. Reproduce intense controller movement for at least 5 minutes.
4. Check frame-gap logs: no gap >25 ms attributable to main-thread input bursts; no interpolation timeout; no 171 s stall.
5. If a stall repeats, capture log boundaries and identify whether VT, decode callback, or WindowServer present stopped.
6. If verification is clean, commit the current production baseline before S0.2; do not mix probe instrumentation into that commit.
Acceptance: no reproduced active-operation freeze; any remaining gap has a named owner and p50/p95 table; worktree has a clean production baseline.

### S0.2 Half-day present probe
Files: temporary branch or guarded diagnostic only; no permanent present-thread rewrite before the gate.
Steps:
1. Confirm current call is `cb.present(drawable)` and capture real-stream baselines on the built-in XDR display: Native 1080p and 2160p MetalFX, same SDR/HDR source, `dec-pres` p50/p95, `sub-pres`, `target-lead`, `pres-lag`, GPU p50/p95, HUD mode, skipped frames. Run each mode 60–90 s × 2 rounds; reserve longer 5–10 min runs for S0.1 stall stability.
2. Attribute the 2160p MetalFX GPU rise from 2.8–3.0 ms to 4.1–4.6 ms with a controlled A/B: same display, same clip or stream, SDR vs HDR10, trace on/off, no other process.
3. Add a guarded diagnostic path: decode callback only retains the newest `CVPixelBuffer`; an independent serial render queue calls `nextDrawable()`, renders, and presents. Never call `nextDrawable()` on the VT decode callback. A/B `displaySyncEnabled = true/false`; record tearing and compositor state.
4. Optionally compare `cb.present(drawable, atTime: update.targetPresentationTimestamp)`; do not assume it helps.
5. Do not build an `AVSampleBufferDisplayLayer` prototype: it has no `presentedTime`/`addPresentedHandler`, so its software timestamps are not comparable. A true visual baseline requires an external 240 fps camera, which is out of scope unless such hardware is deliberately added.
Acceptance: one table with p50/p95 for all variants. Primary gate is an absolute `dec-pres` p50 reduction ≥7 ms plus confirmation that one full 120 Hz presentation period was removed, with p95 not worse, no tearing/correctness regression, and HUD evidence; `sub-pres` is corroborating only. If the gate fails, close present-thread and Direct work for this cycle.

### S0.3 Fix documentation contradictions
Files: `README.md` only. The plan itself is already synchronized.
Steps:
1. Reflect that Present 3 is removed and frame generation is Native or 30→60 only.
2. State exact 1440p behaviour: first-launch backing-short-edge default MetalFX; Neural selection at 1440p falls back to Lanczos.
3. State that D1–D9 are accepted and VT low-latency SR 1080p is rejected.
4. Fix any README-only stale URL or claim.
Acceptance: no README claim contradicts this plan; no production code is modified in S0.3.

## Slice 1 — SDR and HDR10 Calibration

Timebox: 1–2 weeks.

### S1.1 Color contract
Files: `Sources/PS5Stream/Renderer.swift`, shaders, `SettingsPanel.swift`.
Steps:
1. Define one RGB working space per frame: BT.709 SDR or BT.2100 PQ HDR10.
2. Apply exactly one range/transfer conversion from decoded YCbCr; avoid double gamma and double tone mapping.
3. Query current display headroom/capability; stop hard-coding 1000 nits as universally valid.
4. Implement Auto reference-like mapping with soft roll-off to headroom; add optional highlight/brightness preference.
5. Refresh mapping on display change and external-display hot-plug.
Acceptance: SDR greyscale/ramp, HDR10 PQ ramp, and APL patterns render correctly on built-in XDR and at least one external display; no obvious clipping, grey washout, or SDR-on-HDR over-brightness.

### S1.2 Validation harness
Files: test assets, README/plan.
Steps:
1. Add a small set of local test clips: SDR BT.709 limited/full range, HDR10 PQ, and black/white patterns.
2. Record screenshots and HUD state for built-in and external display.
3. Add a color/latency note that the Metal HUD may affect Direct/compositing tests.
Acceptance: a matrix with display, mode, pixel format, color space, EDR headroom, observed clipping, and pass/fail.

## Slice 2 — Lightweight Boundaries and UI收口

Timebox: 1 week.

### S2.1 Split only the seams that hurt
Files: `Sources/PS5Stream/Renderer.swift`, new small types if needed.
Steps:
1. Separate Decode, Scale+Color, Present, Telemetry, Epoch Reset behind narrow interfaces.
2. Keep current file/queue structure where it is already simpler.
3. Add effective-scaler state to telemetry and settings.
Acceptance: changing scaler or display no longer requires editing unrelated present code; no broad rewrite of the renderer.

### S2.2 Badge, menu UX, and display classification
Files: `Sources/PS5Stream/SettingsPanel.swift`, `Renderer.swift`, `main.swift`.
Steps:
1. Make ContentBadge hidden by default; show from settings or a hotkey.
2. If always-on monitoring is enabled, move badge rendering into the final Metal pass.
3. Label 1440p as external/low-GPU option but keep it selectable.
4. Show effective scaler at current target: Native / MetalFX / Lanczos / Neural HQ/Fast.
5. Replace the backing-short-edge heuristic with a CoreGraphics native display-mode query: prefer the mode with `kDisplayModeNativeFlag`, otherwise the largest `pixelWidth × pixelHeight`; fall back to backing short edge only when native modes are unavailable.
Acceptance: AX/OCR verification that labels update correctly, no native subview is present when badge is off, and first-launch classification matches the connected display's native mode rather than its scaled UI size.

## Slice 3 — As-Needed Quality and Motion Work

Timebox:按需, after Slices 0–2 gates.

### S3.1 Spatial upscaling
Steps:
1. Audit FSRCNNX shader precision (`half` vs `float`), X16 vs X8 feasibility, and intermediate pass count.
2. Compare MetalFX Spatial + CAS, FSRCNNX Fast, and Lanczos on p50/p95 GPU, visible sharpness, and active-play stability.
3. Remove VT low-latency SR from 1080p candidates on this machine; keep only a documented unsupported result.
Acceptance: chosen default has measured p95 GPU and visible A/B evidence; no unsupported API in the menu.

### S3.2 Motion 30→60
Steps:
1. Keep default off.
2. Measure active-operation p95/max frame gap, interpolation timeout count, and reported `dec-pres` overhead.
3. Use a realistic gate: generated frame p95 must fit the 60 fps presentation budget in practice and must not introduce active-play freezes. Do **not** use 8.33 ms as a universal hard gate when local VT is ~15 ms.
Acceptance: if no implementation passes, leave motion opt-in and document why.

## Alternatives Considered

- Copy Veyra's full graph: rejected; generic player assumptions and GPL code do not fit this live stream.
- Copy GPTK present-thread immediately: rejected until the half-day present probe proves a scheduling benefit.
- Keep fake 90/120 FPS modes: rejected; only Native and 30→60 reflect real source/generated frames.
- Hide 1440p based on screen: rejected; Auto default is enough, manual option must remain available.
- Pursue Direct-to-display through window tweaks: rejected for now; clean Metal control also composited.
- Schedule VT low-latency SR for 1080p: rejected; local probe proves 2× cannot ingest 1080p.
- Require `p95 ≤ 8.33 ms` for 30→60: rejected; contradicts measured VT cost and would guarantee failure.

## Risks

- Present probe may require temporary code paths that destabilize the renderer; keep them behind flags and remove them after measurement.
- Display EDR APIs vary by screen and macOS version; use runtime capability checks.
- Input coalescing may change controller feel; verify with real gameplay, not only logs.
- Lowering queue depth or disabling sync can introduce tearing; record HUD/visual state.
- Display classification changes are deferred to S2.2; S0 keeps the existing backing-short-edge heuristic so the baseline and probe stay comparable.
## Evidence Gaps

- Whether a guarded direct present path can improve `dec-pres` p50 by ≥7 ms absolute and remove one 120 Hz presentation period.
- Cause of 2160p MetalFX GPU rising from 2.8–3.0 ms to 4.1–4.6 ms.
- Real-controller p50/p95 after the ordered button-edge queue and bounded interpolation wait.
- Whether 2160p content is visibly sharper than Native on the internal XDR panel after final resampling.
- FSRCNNX shader precision/pass count on current M2 Max.
- Full SDR/HDR10 matrix on built-in XDR and external displays.
- True glass-to-glass latency requires external camera capture; no software timestamp in this app can replace it.

## Evidence Gates

1. D1 display mapping is locked to the current backing-short-edge heuristic for S0; S2.2 replaces it with a native CoreGraphics display-mode query. Revisit only with measured latency or sharpness evidence.
2. HQ 4K stays selectable with a warning; S3.1 decides whether optimized Neural HQ meets the quality/latency gate, otherwise it remains warning-only and never becomes the high-DPI default.
3. `AVSampleBufferDisplayLayer` is rejected by API evidence; no prototype unless a hardware visual baseline is deliberately introduced.
4. HDR validation uses built-in XDR plus the connected 3440×1440 external and the connected 1920×1080 display as the SDR reference; if the 1080p panel is absent, use the 1440p external with HDR disabled.

## Sources

- Veyra repository: https://github.com/Likely7/Veyra-NRVideo
- Veyra product spec: https://github.com/Likely7/Veyra-NRVideo/blob/main/VEYRA_PRODUCT_SPEC_V1.md
- Apple Game Porting Toolkit present-thread reference: https://github.com/apple/game-porting-toolkit/blob/main/game-porting-skills/skills/using-metalfx-frame-interpolation/references/present-thread.md
- Apple `CAMetalDisplayLink`: https://developer.apple.com/documentation/quartzcore/cametaldisplaylink
- Apple `MTLFXFrameInterpolator`: https://developer.apple.com/documentation/metalfx/mtlfxframeinterpolator
- Apple `MTLFXFrameInterpolatorDescriptor`: https://developer.apple.com/documentation/metalfx/mtlfxframeinterpolatordescriptor
- Apple `VTLowLatencyFrameInterpolationConfiguration`: https://developer.apple.com/documentation/videotoolbox/vtlowlatencyframeinterpolationconfiguration
- Apple `VTLowLatencySuperResolutionScalerConfiguration`: https://developer.apple.com/documentation/videotoolbox/vtlowlatencysuperresolutionscalerconfiguration
- Moonlight macOS client: https://github.com/moonlight-stream/moonlight-qt
- SmoovPlay: https://github.com/smoovplay/smoovplay
- chiaki-ng: https://github.com/chiaki/chiaki-ng
- Local evidence: `plans/2026-11-27-p0a-latency-instrumentation.md`, `docs/learnings/2026-11-27-apple-frame-generation-latency.md`, local VT probe output, real-stream logs.

## Handoff

Slice 0 is authorized: S0.1 → clean baseline commit → S0.2 probe. Later slices remain proposals until their gates and separate authorization are met. No Veyra-style architecture rewrite or permanent present-thread work before the S0.2 result.

# Plan: Mac Veyra-Class Remote Play Roadmap
Date: 2026-11-28 · Status: Slice 0 complete; active priorities are 30→60 motion stability and SDR dark-gradient continuity, followed by fork/README alignment

## Objective

Turn `PS5Stream` into a Mac-native, Veyra-class remote-play client: sharper image, lower latency, correct SDR/HDR display behaviour, and stable 30→60 motion during active play. The target is the *contracts and engineering discipline* of Veyra, not a literal port of its GPL/AGPL code or its generic local-player assumptions.

This plan covers PS5 Remote Play first. Local file/capture sources are test harnesses only.
- The user confirmed that 30→60 is the project's main goal and that dark-gradient separation is the current colour priority. Both are now active work, not later experiments.
- User confirmed that enabling Artifact Clean-up removes the dark-gradient separation; keep it as the preferred remedy and treat final-pass deband as a fallback.
- User confirmed the freeze is gone after the still-scene fix, but 30→60 motion still drops frames intermittently during active play. This is now the blocking stability task.

## Scope

In scope:
- Present-path diagnosis and minimum-risk latency reduction.
- SDR and HDR10 (PQ) correctness on built-in XDR and external displays.
- Lightweight internal boundaries: decode, scale/color, present, telemetry, reset.
- Stable Native and 30→60 motion, including active controller movement; no visible frame-pair stutter or dropped real frames.
- Smooth SDR dark gradients: no visible band boundaries or split between 8-bit interpolated frames and 10-bit source frames.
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

- Committed baseline: `114b031` (`Establish low-latency baseline and slice 0 plan`).
- The current working tree adds the Slice 0 present probe and is deliberately **not committed**: no explicit commit authorization was given, and S0.1 real-controller verification is still blocked by the user's live PS5 session.
  - Guarded `--present-probe link|direct` and `--display-sync on|off`.
  - Bounded global `dec-pres` rings plus direct-path source/decode/emit/display gap telemetry.
  - `CAMetalDisplayLink` and direct modes share one render body; the decoder never calls `nextDrawable()`.
  - Ordered button-edge queue; analog state remains coalesced at 250 Hz.
  - `render: output gap` logging; `frame gap` wording was misleading because the measure starts at enqueue.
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
  - 2160p MetalFX: 4.1–4.6 ms with `CAMetalDisplayLink`. Attribution is complete: this is the present-path GPU command-buffer window, not a MetalFX descriptor or kernel regression. Direct sync-off with the same graph is 2.86–3.29 ms.
  - Long 171 s render gap: bounded interpolation wait and ordered input edges are in place. No recurrence appeared in the available live logs, but a 5-minute real-controller stress test remains blocked while the user's session occupies the console.
  - Dark-gradient banding is separately reported: gray ramps split into obvious steps in dark scenes. Do not attribute it to transfer/gamma until a pixel-level A/B separates source quantization, limited/full range, VT interpolation output bit depth, MetalFX colour mode, and display mapping.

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
11. `interpBacklog < 2` gates generation on decoded-frame arrival, but the VT emit pair reaches `enqueue` after the model finishes; output gap and real-frame drops must be measured at emit, not inferred from decode timing.
12. Generated output is 8-bit (`kCVPixelBufferPixelFormatType_420YpCbCr8BiPlanarVideoRange`) even for a 10-bit source: `FrameInterpolator.start` uses `cfg.destinationPixelBufferAttributes`. Any dark-ramp discontinuity between real and generated frames is therefore a concrete hypothesis, not yet the proven root cause.
13. Real-stream present A/B on built-in XDR (90 s each): link `dec-pres` p50/p95 29.36/33.12 ms; direct sync-on 21.63/26.10 ms; direct sync-off 5.23/19.41 ms. Sync-off clears the numeric latency gate but has no HUD/tear evidence, so it is not adopted as a product default.
14. 2160p MetalFX GPU rise entered with `710ca9f` (`CAMetalDisplayLink`), not with a scaler change. The descriptor and MetalFX encode are unchanged; direct sync-off shows that scheduling/compositor state dominates the measured command-buffer window.
15. `AVSampleBufferDisplayLayer` has no `presentedTime` or `addPresentedHandler`; this was checked in the macOS 27.2 SDK and by compilation. It cannot provide a comparable software latency baseline.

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
| D4 | Motion 30→60 is opt-in; default can stay off, but active-motion stability is a blocking product task | Implemented; field validation open | Hard freezes were removed by planner/cadence fixes and by replacing the global token queue with one bounded VT pair. A newer unique frame expires the pair, while a duplicate of the same picture cannot cancel an in-time result. Local still/motion playback holds 60 fps without cooldown; real PS5 and FEC recovery still need field validation. |
| D18 | A static picture does not imply a 30 fps game. The 60 fps transport keeps presenting 60 real frames; VT work is skipped only when there is no motion. The selected generation mode is authoritative and never auto-disables from cadence. | Accepted | Previous logic alternated real/drop in `stillScene` and cadence detection toggled generation off/on during menus and low-motion scenes. Both were removed after live logs showed visible flapping. |
| D5 | Keep 1440p visible in the manual menu | Accepted | Auto default is enough; manual option remains available for external displays. |
| D6 | Present is 1 or 2 frames only; 3 removed | Accepted; code already updated | No evidence 3 helps; more queueing can add latency. |
| D7 | ContentBadge hidden by default; show via settings/hotkey; Metal-render only if always-on monitoring is required | Accepted | Avoids遮挡 and subview interference. |
| D8 | GPTK present-thread is not a Phase 0 implementation target | Accepted | First prove whether a simpler present path changes `target-lead`/`dec-pres`. |
| D10 | Keep `CAMetalDisplayLink` as the product default; keep direct/sync-off as guarded diagnostics only | Accepted | Numeric latency gate passed without HUD/tear evidence. Adopting tearing-prone sync-off without visual verification would trade a measured win for an unchecked correctness risk. |
| D11 | Treat 25–40 ms gap logs as output cadence, not source stalls | Accepted | Measurement starts in `enqueue`; 30→60 intentionally emits frame pairs. Input-age correlation was coincidental. |
| D12 | Do not change SDR/HDR transfer or gamma from an unverified hypothesis; first A/B source range, 8-bit generated frames, scaler colour mode and display mapping | Accepted, tightened | Dark-gradient separation is now a concrete symptom; previous BT.709↔sRGB guesses failed user validation. |
| D13 | `frameLatency` stays 1 or 2; Present 3 stays removed | Accepted | macOS accepts only 1/2; 3 never helped and adds queueing risk. |
| D14 | Fix dark-gradient banding at the earliest quantizing stage; do not mask it with an AI grade or sharpening | Provisional | User confirmed Artifact Clean-up removes the separation. Final-pass deband is default-on but not a substitute; HDR10 behaviour and GPU cost are unvalidated. |
| D15 | Superseded: do not gate generation on instantaneous `gameFPS` | Superseded by D17 | The noisy FPS estimate toggled generation and queue depth every second, making stability worse. |
| D17 | Static scenes never queue VT work; every encoded copy refreshes the interpolation endpoint | Accepted | Generated frames cannot add visible motion to a still picture. Repeated real frames update `previous` while planner emits are safely thinned; VT timestamps use the latest repeated frame. |
| D16 | Artifact Clean-up is the confirmed remedy for dark-gradient separation; final-pass deband is a default-on optional filter | Accepted with condition | User enabled Artifact Clean-up and the separation disappeared. Deband is enabled by default but unvalidated in HDR10; avoid another unverified transfer rewrite. |

| D18 | At most one real frame waits for a VT result; no global emission token queue | Accepted after expert review | A strict global token queue could head-block all real frames after one missing token. `FramePairScheduler` now expires a pair by identity/epoch and emits real frames directly; late generated results are discarded. |
| D19 | Decoder/FEC errors and source gaps clear interpolation history, not cadence or VT session | Accepted | Recovery must not interpolate across a discontinuity. `HEVCDecoder` and `StreamClient` notify `FrameInterpolator.noteDiscontinuity`; the VT session stays alive unless a callback is lost or a hard model error occurs. |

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
    J[Single-pair scheduler + 1-slot mailbox<br/>28 ms deadline / epoch] --> C
    J --> H
    K[Discontinuity reset<br/>FEC / decode / source gap] --> B
    K --> J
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
7. Decision recorded (D10): do **not** ship direct sync-off. Numeric p50/p95 improved, but HUD mode, tearing and external visual correctness were not verified. Keep the guarded diagnostic for future camera/HUD work.
8. S0.3 completed in the same pass: README uses Native / 30→60 wording, documents the guarded flags, and no longer claims an optional 120 mode.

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
1. Keep the product default user-configurable; do not force generation on.
2. DONE: isolate the planning state machine in `Sources/FramePlanning/FrameGenerationPlan.swift` and test it with `Tests/FramePlanningTests`. A duplicate frame is dropped before checking model availability; a busy model emits a real frame but still advances interpolation endpoints; a static scene alternates instead of freezing.
3. DONE: pass `stillScene` from the cadence detector, route every decoded frame through the planner, set real `emittedAt`, split generated/real drops, and expose emit gap and real-age percentiles.

4. DONE: keep repeat detection stable by updating `motion` only on non-repeat frames and detecting still scenes from a long repeat run. Removed the instantaneous `gameFPS` gate that toggled generation and queue depth.
4b. DONE: deterministic still/motion/burst playback shows no collapse with generation always active in explicit 30→60 mode. Neither a duplicate 16.7 ms later nor a newer unique picture expires an in-time pair: the duplicate is dropped, the unique parks in the one-slot mailbox. Only a 28 ms deadline or a third source frame behind releases the pair early.
6. DONE in code, PARTIAL in validation: generation owns one in-flight VT job plus a one-slot mailbox that parks a unique picture instead of expiring an in-time pair; generation phase is stream-index based (no wall-clock credit); a measured 28 ms deadline (20 ms expired before every callback in controlled playback), a 300 ms lost-callback watchdog, real-only fallback, and a 2 s/3-late cooldown. Recovered FEC with zero loss no longer resets endpoints. Presentation pacing reads only the display link target clock. Pure gate/placement/phase/discontinuity tests pass.
7. DONE: async VT completion and deadline race prevent a late result from blocking later decoded frames; stale generated frames are discarded while the paired real frame presents in order. When the pair is busy the newest picture parks in the mailbox (released by its 28 ms timer if VT never returns); genuine pass-through stays immediate when the model is failed or cooling.
8. DONE: added focused regression tests for repeated-frame placement, mailbox vs pair expiry, stream-index phase, target-clock presentation gate, recovered-only FEC, stale interpolation jobs, one-pair exclusivity, deadline expiry, unique-frame passthrough, and native/off modes. 34 focused tests pass.
9. DONE in code: 1 Hz watchdog reports decode/emit age, queue depth and VT in-flight when generation is active. FEC loss, decoder errors, parameter-set changes and >100 ms source gaps clear interpolation history without resetting cadence.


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

- Resolved: whether direct present can improve `dec-pres` p50 by ≥7 ms — yes, sync-off by 24.13 ms with p95 also improved, but visual verification is missing.
- Resolved: 2160p MetalFX GPU rise — `CAMetalDisplayLink`/compositor scheduling, not a scaler regression.
- Resolved: 25–40 ms gap classification — output cadence/queue sampling, not source/network/decode.
- Remaining: HUD/tear appearance of direct sync-off and true glass-to-glass latency; requires camera or equivalent visual baseline.
- Remaining: real-controller 5-minute stress result and corroborating VT p50/p95/p99 with strong Wi-Fi/FEC corruption; blocked by the live console session. Local deterministic 30→60 playback after the single-pair fix showed no cooldown or freeze and held 60 fps in motion phases.
- Remaining: SDR banding A/B on the new provisional deband step; compare `--deband`/`--no-deband` with sharpness 0 vs 0.5 and native/1440p/2160p on an 8-bit ramp.
- Remaining: FSRCNNX shader precision/pass count and full SDR/HDR10 matrix; unchanged.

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

Slice 0 implementation, measurement and documentation are complete. Active work is 30→60 stability during motion; Artifact Clean-up is user-confirmed to remove dark-gradient separation. Fork/README alignment follows. Product defaults remain `CAMetalDisplayLink`, Present 1/2 and link mode. Direct sync-off stays behind a flag.

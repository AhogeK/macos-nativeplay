# Design: 1080p restoration before spatial scaling

Date: 2026-12-02 · Status: draft for approval (revised after expert review)
Owner: develop branch

## Intent

The PS5 stream arrives as compressed 1080p. The runtime currently converts YCbCr to RGB, applies an edge-protected deband, then EWA Lanczos/RCAS. It does not attempt to undo blocking, ringing, mosquito noise, chroma bleed, or residual banding. The goal is to make decoded 1080p look closer to a clean 1080p source **before** any spatial enlargement, then optionally use MetalFX Spatial or EWA Lanczos for the target display.

This is restoration, not detail invention. When the encoder has removed information, no filter can prove the original; the measurable goal is fewer compression artifacts with preserved edges, text, grain character, and temporal stability.

## Decisions from expert review

1. **No capture card.** Do not buy a cheap 1080p capture device: MJPEG/4:2:0/8-bit conversion pollutes the ground truth. Use clean high-bitrate 4K source downsampled to 1080p, synthetic low-latency HEVC degradation, and real PS5 `FrameDump` frames only for validation/blind tests.
2. **SDR first.** First version covers `420v` / BT.709 8-bit SDR only. HDR10 `x420` / PQ is a separate model/parameterization, not a configuration flag.
3. **No BPP-conditioned restoration.** Client `100000 kbps` is only a cap; PS5 rate control varies with scene complexity, and `packetBytes / pixels` is not monotonic with artifact severity (clean static UI can use few bytes; IDR frames use many; high-entropy motion can hit QP limits). Gate 0 records packet bytes/I-P structure for diagnosis only. A is driven by local edge/gradient/flatness statistics. B is a blind multi-QP residual model; do not feed BPP to the CNN. Only after Gate 0 proves a monotonic relation may a real HEVC Slice QP be added as a conditioning input.
4. **Orthogonal A + B.** Do not run A on luma and then B on the A output. B consumes raw normalized luma; A handles chroma-guided reconstruction/edge protection. A may also be a complete fallback mode when B is off.
5. **Chroma stays 960×540 until guided reconstruction.** Do not filter chroma at 960×540 and then bicubic it. Luma-guided chroma upsampling belongs in the Clear stage.
6. **No synthetic grain before scaling.** The current `debandRGB` adds a pre-scale grain term; that can be enlarged by EWA/MetalFX and sharpened by RCAS. Restoration must preserve existing variance, not inject dither. Any output-resolution dither is a separate final-stage decision.
7. **Restoration runs at source rate, not display rate.** Verified: `Renderer.preRender` is queued from `submit`/`enqueue` on frame arrival; `displayLinkTick` only presents already-ready frames. Keep that split: restore 60 times/sec, cache the 1080p result, present at 120 Hz. A 4 ms cost affects latency/FG headroom, not 120 Hz display capability.
8. **Backend is hand-written Metal first.** Use `MTLComputePipelineState` / fp16 buffers, following `NeuralUpscaler.swift`; Core ML/ANE is an experiment only if Metal cannot meet budget. Do not introduce a cross-engine copy before measuring.
9. **Fallback is monitor-driven, one-way, and not mid-frame.** Metal command buffers are asynchronous. Use `gpuEndTime - gpuStartTime` for the whole `preRender` command buffer, not a guessed single-pass timer: enter degraded mode after 3 consecutive over-budget frames and lock until the user changes mode or reconnects. Do not recover from off-state GPU time; that creates an enable/disable flicker loop. The restoration pass budget (<1.5 ms) is measured offline by the probe, separately from the runtime total budget.
10. **Remove 2K/4K supersampling from this design's acceptance.** Spatial scaling is decoupled; 4K→2K supersampling is a separate future decision.

## Current-code facts

- `HEVCDecoder.swift` requests `420v` for SDR and `x420` for HDR; luma is 1920×1080, chroma is 960×540.
- `Renderer.swift` resolves `RestorationMode.effective`; HDR/10-bit and budget-locked frames resolve `off`. `clearfrag` runs before the EWA scale pass.
- `ClearShaderSource.swift` `debandRGB` supports optional grain. Classic calls it with grain off after the bilateral; legacy is the only path that adds grain.
- `OutputResolution.cleanup` is a storage/migration alias only; `SettingsPanel` exposes the restoration mode row, not a second clean-up switch.
- `NeuralUpscaler.swift` is hand-written Metal compute (`MTLComputePipelineState` + `makeLibrary`), with a Metal 4 tensor path; it is **not** Core ML or MPSGraph.
- `FrameDump` already exists for raw decoded-plane inspection.

## Switch semantics (chosen: Option 2)

Use **one** `Restoration` row with `Off / Classic`; `Neural` is hidden until Phase B. Do not add a second visible toggle.

- `off`: no restoration; current `cleaning == false` behavior.
- `legacyClear`: old `debandRGB + grain`; debug/offline comparison only, not in the user UI.
- `classic`: luma-only 3×3 bilateral + grainless wide-tap deband; `strength=0` is an exact identity.
- `neural`: phase B luma model; automatic downgrade only as a one-way session lock.
- Default for a new profile: `off` until Gate A passes. Migration: old `cleanup=false → off`, `cleanup=true → classic`; absent/invalid → `off`; no automatic jump to `neural`.
- `OutputResolution.cleanup` remains a migration alias only; the UI stores the new mode.
- `ClearUniforms` carries `restorationMode` (`0=off`, `1=classic`, `2=legacyClear`; `neural` resolves 0) and `restorationStrength` (0...1); `strength=0` is a zero-residual identity check.

## Goals

1. Reduce visible compression artifacts at 1080p: blocking, ringing, mosquito noise, chroma bleed, residual banding.
2. Preserve text, thin edges, texture, and motion; do not add halos or plastic smoothing.
3. Keep the source-rate restoration within budget so VSync 60, Low latency, and Frame generation remain valid.
4. Keep spatial scaling separate: Native, MetalFX Spatial, or EWA Lanczos + RCAS.
5. Produce an offline A/B harness and a live P95 check before runtime integration.

## Non-goals

- Recovering the exact pre-encode image.
- Generative detail hallucination or 2x/4x SR as the main path.
- Replacing the HEVC decoder or its in-loop DBF/SAO.
- Adding a second visible restoration toggle.
- Changing frame generation in the first phase.

## Constraints

- M2 Max, 38-core GPU, 64 GB; 1080p60 source, 120 Hz display option.
- HDR10 path is x420/PQ and is out of scope for the first model.
- `cleanup` must remain backward-compatible or migrate cleanly; no duplicate switches.
- No runtime code before this design is approved.

## Approaches considered

### A. Classical artifact-aware restoration

A Metal pass at 1080p that estimates local edge strength, applies edge-protected deringing and low-gradient smoothing, and performs luma-guided chroma reconstruction. It is deterministic, cheap, and easy to fall back from. It cannot restore lost texture, and VideoToolbox already applies in-loop DBF/SAO; it must be validated, not assumed.

**Task 4 update (2026-12-02):** the probe found and fixed a low-level `chromaBicubic` weight
collapse: the old `c / max(wsum, 0.0001)` returned chroma `(0,0)` at high contrast, producing green
fringes around white text. The continuous bilinear blend and `ClearChromaRegressionTests` cover it.
`Left` is `shiftX=+0.25`, `shiftY=0`; no vertical shift is missing. Classic is a luma-only bilateral
(`baseChroma`; `exp(-(d*d)/0.0006)`; flat gate 0.003–0.02) plus a grainless wide-tap deband. Full
PSNR/SSIM is at least off, scene4 texture is preserved, strong-edge text is identical, and temporal
is stable. The as-written GT-gradient text gate is unmet because GT is sharper than off; Option A
(strong-edge `>= off`) is accepted. Task 5 wired on 2026-12-03. The grainless-deband comparison on
2026-12-03 reduced scene3 plateaus and improved HEVC PSNR/SSIM; it is included. Residual visible
banding remains a Gate A check.

### B. Learned 1x restoration

A small residual CNN at 1080p:
- input normalized luma; output 1x residual/detail; chroma stays on the guided path;
- ARCNN/DCAD/DnCNN-style compact network first; NAFNet/SCUNet/Restormer are quality ceilings, not first live choices;
- trained on clean/high-bitrate 1080p → low-latency HEVC pairs;
- converted to hand-written Metal compute; fallback to A/off on deadline misses.

Pros: can suppress complex compression patterns. Cons: needs paired data, can hallucinate/smooth, and may exceed budget.

### C. 2x/4x true SR

Rejected as the main line. Apple 4x is 477–516 ms/frame; Apple low-latency is capped at 1280×1280; compact 2x FSRCNNX is 4.5–19.2 ms before quality validation. Keep as a future optional experiment only.

## Pipeline

```text
HEVC decode 420v (SDR)
  → packet stats (Gate 0 offline only; not runtime conditioning)
  → Luma restoration B (1x, r16Float, raw normalized luma)
  → Clear: luma-guided chroma upsampling + color + optional deband
  → Spatial scale (Native / MetalFX Spatial / EWA Lanczos)
  → RCAS (only when scaling)
  → present
```

- `classic`: A handles local edge/deringing and luma-guided chroma reconstruction; no B.
- `neural`: B handles raw normalized luma; A only handles chroma guidance/edge protection. **Never A→B on luma.**
- `off`: no new restoration. `legacyClear` is debug/offline only.
- Frame generation is out of scope for phase 1. Restore real decoded frames first; decide FI interaction after A/B quality is proven.

## A: concrete first cut

- Input: normalized SDR luma/chroma; explicit video-range normalization.
- Luma: soft-gated deringing around high-contrast edges; low-gradient smoothing/deblock only when local gradient/variance statistics say it is safe; no frame-level BPP switch.
- Chroma: luma-guided upsample/despeckle integrated with `Clear`, not a separate 960×540 filter.
- Grain: preserve existing variance; remove synthetic pre-scale `grain` from `debandRGB`; no dither before scaling.
- UI/semantics: one `Off / Classic / Neural` control; no second visible switch; `legacyClear` only for debug/offline comparison.
- Budget target: **<1.5 ms/frame** at 1080p.

## B: concrete first cut

- Train a 1x luma residual CNN on paired 1080p data; start with a 3–5 layer ARCNN/DCAD-style model.
- Data: 4K clean/high-bitrate sources downsampled to 1080p; low-latency HEVC at measured QP/bitrate bands; real PS5 frames only for validation. Do not use 1080p console recordings as GT.
- B is a **blind multi-QP residual CNN**: train across low-to-high QP bands; let local pixel features decide the residual. Do not feed `packetBytes/pixels`; only consider real slice QP after Gate 0 proves it is needed and monotonic.
- Input/output: normalized luma, `r16Float`; chroma remains on the guided path.
- Budget target: **<4 ms/frame** at 1080p; monitor a sliding window and degrade to A/off with hysteresis.
- Backend: hand-written Metal compute first; Core ML/ANE only if Metal misses budget.

## Measurement plan

### Gate 0 — artifact diagnosis before any filter

- per-frame packet bytes and I/P frame structure (record only; no BPP conditioning); record `receivedAt`, not a fabricated PTS;
- 30-frame sequence capture, not a one-shot frame;
- PPS/slice QP if parsing is practical; otherwise leave QP unknown and rely on blind multi-QP training;
- four scene classes: sharp HUD/text, saturated red/blue UI, dark gradients, fast motion/vegetation.

Artifact counts decide whether A needs luma deblocking at all. If blocking is already handled by VideoToolbox, spend the budget on deringing and chroma reconstruction.

### Offline and live checks

- Offline matrix: Native, Clear, A, B, A+B. Define **B = neural luma + existing chroma** and **A+B = neural luma + A’s guided chroma**; `A+B` is not a luma serial chain. Compare `A + deband` against `A` with `debandRGB` disabled/reduced; same frames, same display target; full-reference only with a clean reference; no-reference blockiness/ringing plus blind preference.
- Live: decode + Clear + scale + RCAS concurrently; GPU time, P95, frame pacing; warm up to avoid P-state distortion.
- Temporal: 20–30 consecutive frames; flicker/oscillation.
- SDR only for phase 1; HDR separate later.
- Scale check: Native, MetalFX Spatial, EWA Lanczos; RCAS after scale only.

## Acceptance criteria

A phase:
- visible reduction of ringing/chroma bleed on real clips;
- text edges not softened or shifted;
- <1.5 ms/frame at 1080p;
- no 30-frame flicker;
- fallback to `classic` or `off` with one control; `legacyClear` is available only as a debug/offline comparison.

B phase:
- blind preference over Native, Clear, and A on at least 10 real clips;
- <4 ms/frame at 1080p, measured 3 times, including live concurrency;
- no HDR/SDR color regression (SDR only in phase 1);
- one-way fallback after 3 over-budget `preRender` frames; locked until user mode change or reconnect.

Full feature:
- spatial scaling remains separate; no 2K/4K supersampling acceptance in this project;
- no regression in VSync 60, Low latency, Frame generation;
- `swift test` and packaging pass.

## Risks

- VideoToolbox already deblocks; A may over-smooth.
- Synthetic HEVC may not match PS5 rate control; real frames are validation only.
- Text/UI are unforgiving; reject models that invent strokes.
- HDR PQ is a different domain; do not reuse SDR thresholds.
- Restoring before FI changes what VT interpolates; keep FG out of phase 1.
- A 1x model can still exceed 60 fps budget; 4 ms is a latency/headroom cost, not a 120 Hz display impossibility.

## What is left to the builder

- Choose exact A filter constants after Gate 0.
- Choose B model/architecture after the small-model benchmark.
- Decide whether A lives in `clearfrag` or a separate pass after profiling.
- Build model/weight pipeline and licensing record.
- Write the implementation plan after this design is approved.

## Evidence

Ledger: `.omp/research/restoration/restoration-gate0/evidence.jsonl` (27 sources, 27 verified, 0 unverified; deep coverage, 6 channels, 6 resource classes).
Coverage: `.omp/research/restoration/restoration-gate0/coverage.txt`.

Key local facts: `HEVCDecoder.swift` (420v/x420), `ClearShaderSource.swift` (`debandRGB`, grain), `Renderer.swift` (`cleaned = cleaning && !info.isTenBit`), `NeuralUpscaler.swift` (Metal compute), `FrameDump.swift` (raw-plane diagnostic).

# 1080p Restoration Phase B Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development
> (recommended) or superpowers:executing-plans to implement this plan task-by-task.
> Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Determine whether 1x luma restoration can improve native 1080p crispness without
inventing detail, then validate it against a cheap clamped-sharpening baseline before any runtime
integration.

**Architecture:** Phase B stays at 1080p before spatial scaling. `Classic + Clamped CAS` is a
separate 1080p second pass over the `clearfrag` `rgba16Float` output; learned luma is a 1x residual
model that feeds the shared `chromaBicubic` path. Runtime inference, if accepted, uses hand-written
Metal compute with fp16 buffers; Core ML/ANE is only a budget fallback experiment.

**Tech Stack:** Swift tools 5.9 per `Package.swift`, macOS 27, Metal compute, XCTest/Swift Testing,
`EnhancementProbe`, Python training on M2 Max (PyTorch MPS or MLX), low-latency HEVC fixtures.

**Spec:** `.omp/design/1080p-restoration-design.md`

**Status:** Draft for user review. Do not write training code, model code, shader/runtime code,
or product tests until this plan is approved.

## Global Constraints

- SDR `420v` 1080p60 only. HDR10 `x420`/PQ and 1440p/4K remain separate future work.
- Swift tools 5.9; deployment target macOS 27; no dependency, target-list, or linker changes.
- `Classic` is the accepted Phase A baseline. `strength = 0` must remain an exact identity.
- Source-rate restoration only: `preRender` on decoded-frame arrival; never `displayLinkTick`.
- `B` means neural 1x luma + shared `chromaBicubic`, without `debandRGB`. `A+B` means neural 1x
  luma + shared `chromaBicubic` + grainless `debandRGB`; never serial A luma before B luma.
- No synthetic pre-scale grain or dither. Any final-stage dither is a separate decision.
- Learned luma budget: <4.0 ms/frame at 1080p, measured three times. Clamped CAS target: ~0.15 ms.
- Runtime inference line: hand-written Metal compute with fp16 buffers, modeled on
  `Sources/EnhancementProbe/NeuralUpscaler.swift`. Core ML/ANE only if Metal misses the 4 ms budget.
- No new public toggle until acceptance. `RestorationMode.neural` remains hidden until gates pass.
- AI-only artifacts stay on `develop`; `master` receives non-AI cherry-picks only.
- Training/export scripts are AI-only: `.omp/tools/restoration-b/`; generated data and weights live
  in `.research/20261203-restoration-b/`. `master` receives no research scripts or weights.

## Review Focus

- 1:1 native pixels versus window-stretched `Native`: a soft window must not be mistaken for
  encoder softness. Attribution task pins this with a saved 1:1 comparison and a decision record.
- Text stroke hallucination or ringing: synthetic sharp UI/text fixtures must show no invented
  strokes and no white/black overshoot beyond the local 3×3 range.
- Pure L1/PSNR regression mean: loss ablation must show that edge/gradient loss improves perceived
  crispness without increasing hallucination or temporal instability.
- Fast motion and 30-frame flicker: B and A+B must not breathe, ghosts, or oscillate.
- Held-out frame/packet pairing: `FrameDump` must bind one packet-stats record to one decoded frame
  by decode token; a decode failure or missing image must drop that token without shifting later records.

## Approaches Considered

1. **Learned 1x luma residual CNN only** — strongest chance to tighten edges and restore local
   structure, but pure L1/L2 tends to regress to a soft mean and training domain shift can hurt text.
2. **1080p Clamped CAS / constrained deconvolution** — cheap and safe because the result is clamped
   to the local 3×3 min/max; it can raise edge contrast but cannot rebuild lost texture. Must be
   measured before committing to training.
3. **Temporal 1x restoration** — higher theoretical ceiling but needs motion alignment and has
   ghosting risk; defer until single-frame arms are understood.

Chosen order: attribution → reliable held-out capture → clamped CAS baseline and early-stop →
dataset/loss ablation → Metal fp16 bridge → five-arm final arbitration → runtime integration only
if all gates pass.

---

### Task 0: Softening attribution gate

**Files:**
- Create: `.omp/report/2026-12-03/restoration-b/attribution.md`
- Read: `.research/20261202-1445-1080p-restore/gate0/*`

**Interfaces:**
- Consumes: existing Gate 0 PNG dumps and the current `Native` app window.
- Produces: a written decision that separates window-stretch/no-RCAS softness, HEVC compression
  loss, and PS5 upstream TAA/dynamic-resolution softness.

- [ ] **Step 1: Open `Off` and `Classic` Gate 0 PNGs at 1:1 physical pixels**
  Use an image viewer at 100% zoom; do not fit to window. Record scene names and visible defects.

- [ ] **Step 2: Compare with the app `Native` window at the same physical scale**
  Record whether text/line softness appears in the PNG itself or only in the window view.

- [ ] **Step 3: Write the attribution decision**
  If PS5 upstream softness dominates, reduce the Phase B quality target and say so explicitly.
  If window-stretch dominates, open a separate display-adaptation task before model training.
  If HEVC loss dominates, continue to Task 1.

- [ ] **Step 4: Stop gate**
  Do not start dataset generation or training until this report is written and accepted.

### Task 1: Fix FrameDump pairing before held-out capture

**Files:**
- Modify: `Sources/PS5Stream/FrameDump.swift`
- Modify: `Sources/PS5Stream/HEVCDecoder.swift`
- Test: `Tests/FramePlanningTests/FrameDumpPairingTests.swift`

**Interfaces:**
- Consumes: `FramePacketStats`, decode input, and the decode callback for each submitted sample.
- Produces: one packet-stats record per successfully decoded frame, bound by decode token, with no
  retained `CVPixelBuffer` on the async disk queue.

- [ ] **Step 1: Write failing tests for packet/frame pairing**
  Cover: dropped non-IRAP packet does not overwrite a pending record; decode error or missing image
  drops that token without shifting the next capture; two fast decodes keep FIFO order; a captured
  frame consumes exactly one stats record.

- [ ] **Step 2: Run tests to verify they fail**
  Run: `swift test --filter FrameDumpPairingTests`
  Expected: FAIL because the current single slot cannot satisfy token-bound pairing.

- [ ] **Step 3: Replace the single slot with a token-bound FIFO**
  Enqueue stats before decode with a monotonically increasing token; pass the token as
  `sourceFrameRefCon`/decode context; the decode callback reports the token with the image. On decode
  failure or no image, discard that token's record. Pair at capture time by token, not arrival order.

- [ ] **Step 4: Copy plane bytes before dispatch**
  The decode callback copies Y/Cb/Cr bytes into owned buffers; `captureQueue.async` writes only those
  bytes. Do not capture `CVPixelBuffer` across the async boundary.

- [ ] **Step 5: Run focused tests and full suite**
  Run: `swift test --filter FrameDumpPairingTests`, then `swift test`.
  Expected: PASS, 0 failures.

### Task 2: Add 1080p Clamped CAS second pass to EnhancementProbe

**Files:**
- Create: `Sources/RenderShaders/ClampedCasShaderSource.swift`
- Modify: `Sources/EnhancementProbe/main.swift`
- Test: `Tests/FramePlanningTests/ShaderCompileTests.swift`

**Interfaces:**
- Consumes: the 1080p `rgba16Float` texture written by `clearfrag` with `Classic` applied.
- Produces: a `classicClampedCas` probe arm: a separate fragment entry point over a second pass,
  a `strength` uniform, luma-driven contrast adjustment, RGB delta applied with chroma unchanged,
  and a strict per-channel clamp to the local 3×3 min/max.

- [ ] **Step 1: Write a failing shader compile assertion**
  The shader library must contain the fragment entry `clampedCasFrag`; a helper named `clampedCas`
  alone must not satisfy the assertion.

- [ ] **Step 2: Run the test to verify it fails**
  Run: `swift test --filter ShaderCompileTests`
  Expected: FAIL because the new entry point does not exist.

- [ ] **Step 3: Implement the second pass**
  Add a pipeline that renders from the `clearfrag` output into another 1080p `rgba16Float` texture.
  Do not re-enter `clearfrag` or recompute `restorationLuma` + `debandRGB` nine times.

- [ ] **Step 4: Add a real-Metal regression**
  Assert every output RGB channel lies within the local 3×3 min/max; verify a neutral-chroma patch
  keeps its color relationship.

- [ ] **Step 5: Run focused tests and probe timing**
  Expected: median second-pass GPU delta within the ~0.15 ms target on the 1080p fixture.

### Task 2A: Low-cost early-stop gate

**Files:**
- Create: `.omp/report/2026-12-03/restoration-b/early-stop.md`

**Interfaces:**
- Consumes: Task 2 clamped-CAS PNGs and metrics versus `Off`/`Classic` on Gate 0 and HEVC fixtures.
- Produces: GO to Task 3 only if clamped CAS does not already meet the 1080p crispness target.

- [ ] **Step 1: Run the comparison**
  Run `Classic` and `Classic + Clamped CAS` on real Gate 0 and synthetic HEVC fixtures at scale 1.

- [ ] **Step 2: Compare at 1:1 pixels**
  Compare 1:1 PNG views, top-percent gradients, text hard gates, and 30-frame stability.

- [ ] **Step 3: Apply the stop decision**
  If clamped CAS already meets the visual target, write STOP, skip Tasks 3/4/4A/5, and ask the user
  before any training or runtime work.

- [ ] **Step 4: Continue only with a recorded gap**
  If not, record the remaining gap and proceed to Task 3.

### Task 3: Dataset and degradation pool

**Files:**
- Create: `.omp/design/restoration-b-data.md`
- Create: `.omp/report/2026-12-03/restoration-b/dataset-manifest.md`
- Scripts: `.omp/tools/restoration-b/` (AI-only, develop only)
- Data: `.research/20261203-restoration-b/` (local, gitignored)

**Interfaces:**
- Consumes: 4K clean sources, synthetic sharp text/UI charts, low-latency HEVC encoder, and fixed
  Gate 0 real-frame dumps after Task 1.
- Produces: a reproducible manifest of train/validation/held-out pairs and license notes.

- [ ] **Step 1: Define GT construction**
  4K clean source → high-quality downsample to 1080p → normalized luma GT. No 1080p console capture
  as GT.

- [ ] **Step 2: Define degradation pool**
  Multiple low-latency HEVC QP/bitrate bands, synthetic sharp text/UI completion, and scene classes:
  HUD/text, saturated UI, dark gradient, fast motion/vegetation.

- [ ] **Step 3: Define held-out set**
  Real PS5 frames from fixed `FrameDump` sequences, paired with packet stats after Task 1. Held-out
  frames are validation only, never training.

- [ ] **Step 4: Record license and provenance**
  Every source, transform, encoder setting, and split gets a manifest entry.
- [ ] **Step 5: Confirm the boundary**
  All scripts and generated data stay under AI-only or ignored paths; no script enters `master`.

### Task 4: Model candidates and loss ablation

**Files:**
- Create: `.omp/design/restoration-b-model.md`
- Create: `.omp/report/2026-12-03/restoration-b/loss-ablation.md`
- Scripts: `.omp/tools/restoration-b/train.py` (Python, PyTorch MPS or MLX on M2 Max; choose here)

**Interfaces:**
- Consumes: Task 3 manifest and a fixed evaluation split.
- Produces: chosen compact network shape, loss function, exported fp32 weights, and hard gates.

- [ ] **Step 1: Specify network candidates**
  Start with 3–5 layer ARCNN/DCAD/DnCNN-style residual models. NAFNet/SCUNet/Restormer are quality
  ceilings, not first runtime choices.

- [ ] **Step 2: Define loss arms**
  Compare Charbonnier/L1 alone against L1 + gradient/edge loss; a light perceptual term is optional
  only if it does not create hallucinated strokes.

- [ ] **Step 3: Define hard gates**
  Reject any candidate that invents text strokes, exceeds local min/max ringing limits on sharp UI,
  or hurts 30-frame temporal stability.

- [ ] **Step 4: Run the ablation**
  Run both loss arms on the fixed split and record PSNR/SSIM, gradient preservation, text hard-gate
  results, and blind preference notes.

- [ ] **Step 5: Write the report**
  Name the selected model, loss, and fp32 weights path for Task 4A.

### Task 4A: Weight export and Metal fp16 probe bridge

**Files:**
- Create: `.omp/tools/restoration-b/export_weights.py`
- Create: `Sources/EnhancementProbe/LumaRestorer.swift`
- Modify: `Sources/EnhancementProbe/main.swift`
- Test: `Tests/FramePlanningTests/RestorationProbeBridgeTests.swift`

**Interfaces:**
- Consumes: Task 4 fp32 weights and a fixed 1080p luma fixture.
- Produces: fp16 weight payload, hand-written Metal compute inference in `EnhancementProbe`, and the
  `<4.0 ms` offline budget decision before Task 5.

- [ ] **Step 1: Define the fp16 weight payload**
  Quantize fp32 weights to fp16 in `.research/20261203-restoration-b/`; record a checksum and layer
  order in the manifest.

- [ ] **Step 2: Implement the Metal compute probe kernel**
  Follow `NeuralUpscaler.swift`'s `MTLComputePipelineState` style; keep activations in fp16 buffers
  on the GPU. This is offline probe code, not runtime wiring.

- [ ] **Step 3: Verify numeric alignment**
  Python fp32 versus Metal fp16 output: max absolute luma error ≤1/255 in the normalized domain,
  with no NaN/Inf.

- [ ] **Step 4: Verify limited-range identity**
  `420v` luma `[16/255, 235/255]` → normalized `r16Float` → `clearfrag` with the model bypassed
  must be 0 ULP against the existing off path.

- [ ] **Step 5: Gate the offline budget**
  Measure Metal inference three times; require <4.0 ms. If it misses, record the Core ML/ANE fallback
  experiment trigger instead of switching engines silently.

- [ ] **Step 6: Write the bridge report**
  Record timing, numeric error, identity residual, and the GO/STOP decision for Task 5.

### Task 5: Five-arm final arbitration

**Files:**
- Create: `.omp/report/2026-12-03/restoration-b/blind-matrix.md`
- Modify: `Sources/EnhancementProbe/main.swift`

**Interfaces:**
- Consumes: `Off`, `Classic`, `Classic + Clamped CAS`, `B`, and `A+B` outputs for the same frames.
- Produces: final decision on whether `B`/`A+B` materially beats clamped CAS enough to justify
  2–4 ms of extra GPU budget.

Arm definitions:
- `Off`: existing Phase A off path.
- `Classic`: accepted Phase A luma bilateral + grainless deband.
- `Classic + Clamped CAS`: Task 2 second pass after `Classic`.
- `B`: neural 1x luma + shared `chromaBicubic`; no `debandRGB`.
- `A+B`: neural 1x luma + shared `chromaBicubic` + grainless `debandRGB`; no classic luma bilateral.

- [ ] **Step 1: Define the five arms exactly as above**
  `chromaBicubic` is the shared default path after Phase A; do not describe `A+B` as guided chroma
  reconstruction or as a serial luma A→B chain.

- [ ] **Step 2: Define metrics**
  PSNR/SSIM vs GT where valid; top-percent gradients on text/UI; no-reference ringing/blockiness;
  dark-gradient banding coverage; 30-frame temporal flicker; blind preference on held-out clips.

- [ ] **Step 3: Run final arbitration**
  Require `B`/`A+B` to show a material gain over `Classic + Clamped CAS` and pass all hard gates.
  If not, choose clamped CAS and stop; do not integrate a model that only wins PSNR by softening.

- [ ] **Step 4: Record the decision**
  State the advancing arm, failed gates, and whether the attribution report changed the target.

### Task 6: Runtime integration only after acceptance

**Files:**
- Create: `Sources/PS5Stream/NeuralLumaRestorer.swift`
- Modify: `Sources/FramePlanning/RestorationMode.swift`
- Modify: `Sources/PS5Stream/Renderer.swift`
- Modify: `Sources/PS5Stream/SettingsPanel.swift`
- Test: `Tests/FramePlanningTests/RestorationModeTests.swift`

**Interfaces:**
- Consumes: accepted weights, an externally shared `MTLCommandBuffer`, and the existing `preRender`
  pipeline.
- Produces: `RestorationMode.neural` selected only after acceptance, with an explicit one-way
  degradation to `classic` and visible HUD/log state.

- [ ] **Step 1: Define the compute interface**
  `NeuralLumaRestorer(device: MTLDevice, weights: URL) throws` and
  `func encode(luma: MTLTexture, output: MTLTexture, commandBuffer: MTLCommandBuffer) throws -> Void`.
  Never call `waitUntilCompleted()` in the runtime path; timing is measured only in the probe wrapper.

- [ ] **Step 2: Wire effective mode**
  `RestorationMode.effective` permits `neural` only for SDR and unlocked budget. A budget lock maps
  `neural → classic`; `classic` keeps its existing lock to `off`; HDR always maps to `off`.

- [ ] **Step 3: Preserve source-rate execution**
  Encode into the shared command buffer from `preRender` only; cache the restored frame for
  presentation. Do not add work to `displayLinkTick`.

- [ ] **Step 4: Keep degradation observable**
  Show `classic (neural locked)` in the mode line/HUD and print a one-shot degradation log. Reset
  the lock on user mode change or reconnect; do not leave the UI silently on `neural`.

- [ ] **Step 5: Verify budget and regressions**
  Run `swift test`, `Tools/make-app.sh`, and a real 30-frame session. Require <4 ms neural GPU time,
  no oscillation, and no VSync/Low latency/Frame generation regression before public exposure.

## Approved implementation notes

- Task 2: `clearfrag` writes linear-light `rgba16Float`. `clampedCasFrag` should apply `sqrt` to
  sampled luma before computing local contrast weights, so dark edges do not get weak responses
  from linear-space compression.
- Task 4A: after `[0, 1]` inference, write the `r16Float` output back in the original `420v`
  encoded interval `[16/255, 235/255]`, keeping the offset and matrix unchanged. Model bypass must
  remain 0 ULP.
- Task 6: split the single `budgetLocked` boolean into neural-locked and classic-locked states so
  `neural → classic` and `classic → off` degradation paths do not overwrite each other.

## Execution Handoff

Plan complete and saved to `.omp/plans/1080p-restoration-b.md`. Please review it. No training code,
model code, shader code, runtime code, or product tests will be written before approval. After
approval, choose the execution method (subagent-driven or native) before implementation starts.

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

**Status:** Tasks 0-3 complete and committed locally. Native Classic + Clamped CAS is the verified
runtime with persisted strength `0.0`. The 1x lightweight CNN path is terminated after v3 visual
and heldout arbitration; Task 4A/5/6 do not start.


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
  in `.omp/research/20261203-restoration-b/`. `master` receives no research scripts or weights.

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
- Read: `.omp/research/20261202-1445-1080p-restore/gate0/*`

**Interfaces:**
- Consumes: existing Gate 0 PNG dumps and the current `Native` app window.
- Produces: a written decision that separates window-stretch/no-RCAS softness, HEVC compression
  loss, and PS5 upstream TAA/dynamic-resolution softness.

- [x] **Step 1: Open `Off` and `Classic` Gate 0 PNGs at 1:1 physical pixels**
  Done. Preview `View > Actual Size on All`; scene-1 HUD/text ROI inspected at 100% pixels.
- [x] **Step 2: Compare with the app `Native` window at the same physical scale**
  Done. Native window snapshot inspected at 1:1; geometry matches the PNG pair.
- [x] **Step 3: Write the attribution decision**
  Report: `.omp/report/2026-12-03/restoration-b/attribution.md`. Window stretch and Classic are
  ruled out as softening sources; the remaining gap is pre-restoration capture/HEVC and possibly
  PS5 upstream, which this evidence cannot separate.
- [x] **Step 4: Stop gate**
  Accepted. Continue to Task 1; no dataset generation or training before Task 2 early-stop.

### Task 1: Fix FrameDump pairing before held-out capture

**Files:**
- Modify: `Sources/PS5Stream/FrameDump.swift`
- Modify: `Sources/PS5Stream/HEVCDecoder.swift`
- Test: `Tests/FramePlanningTests/FrameDumpPairingTests.swift`

**Interfaces:**
- Consumes: `FramePacketStats`, decode input, and the decode callback for each submitted sample.
- Produces: one packet-stats record per successfully decoded frame, bound by decode token, with no
  retained `CVPixelBuffer` on the async disk queue.

- [x] **Step 1: Write failing tests for packet/frame pairing**
  `FrameDumpPairingTests` covers dropped token, failed decode, FIFO order, one-shot consume,
  64-entry bound, and session reset.
- [x] **Step 2: Run tests to verify they fail**
  RED confirmed: `FramePacketPairing` missing before implementation.
- [x] **Step 3: Replace the single slot with a token-bound FIFO**
  `FramePacketPairing` in FramePlanning; decoder hands token to the per-decode closure; capture
  consumes it by token. HDR/session reset paths clear pending records.
- [x] **Step 4: Copy plane bytes before dispatch**
  `FramePlaneCopy` copies stride-padded rows; the async dump closure holds only owned byte arrays.
- [x] **Step 5: Run focused tests and full suite**
  Focused 6 + 1 pass; full `swift test` passes.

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

- [x] **Step 1: Write a failing shader compile assertion**
  `ShaderCompileTests` expects the `clampedCasFrag` entry point; RED confirmed.
- [x] **Step 2: Run the test to verify it fails**
  Compile assertion failed before the shader existed.
- [x] **Step 3: Implement the second pass**
  Separate `rgba16Float` pass over `clearfrag` output; no Classic recompute.
- [x] **Step 4: Add a real-Metal regression**
  Local 3x3 clamp, neutral chroma, and strength-0 identity tests pass.
- [x] **Step 5: Run focused tests and probe timing**
  Focused tests pass; full suite pass. After warm-up, CAS second pass is 0.188–0.257 ms; the ~0.15 ms
  target is missed because the strict 3x3 clamp needs nine reads.

### Task 2A: Low-cost early-stop gate

**Files:**
- Create: `.omp/report/2026-12-03/restoration-b/early-stop.md`

**Interfaces:**
- Consumes: Task 2 clamped-CAS PNGs and metrics versus `Off`/`Classic` on Gate 0 and HEVC fixtures.
- Produces: GO to Task 3 only if clamped CAS does not already meet the 1080p crispness target.

- [x] **Step 1: Run the comparison**
  Off, Classic, and Classic+CAS on four Gate 0 scenes and the synthetic HEVC fixture at scale 1.
- [x] **Step 2: Compare at 1:1 pixels**
  1:1 crops, top percentiles, green gate, 30-frame scene4 stability, and GPU timing recorded in
  `.omp/report/2026-12-03/restoration-b/early-stop.md`; regenerated after review fixes with a
  same-run clear comparator.
- [x] **Step 3: Apply the stop decision**
  STOP not triggered: CAS still softer than clean GT at 1:1.
- [x] **Step 4: Continue only with a recorded gap**
  GO to Task 3 recorded with top1% `0.6081` vs GT `0.7051`; Task 3 started after user go-ahead.

### Task 3: Dataset and degradation pool

**Files:**
- Create: `.omp/design/restoration-b-data.md`
- Create: `.omp/report/2026-12-03/restoration-b/dataset-manifest.md`
- Scripts: `.omp/tools/restoration-b/` (AI-only, develop only)
- Data: `.omp/research/20261203-restoration-b/` (local, gitignored)

**Interfaces:**
- Consumes: 4K clean sources, synthetic sharp text/UI charts, low-latency HEVC encoder, and fixed
  Gate 0 real-frame dumps after Task 1.
- Produces: a reproducible manifest of train/validation/held-out pairs and license notes.

- [x] **Step 1: Define GT construction**
  4K clean source → RGB crop/Lanczos → role overlay in RGB → one BT.709 tv conversion → raw limited Y.
- [x] **Step 2: Define degradation pool**
  x265 QP 22/28/34/40 with `bframes=0`, BT.709 tv range, zero lookahead, and no scene cuts;
  text/UI hard-gate overlays on real 4K shots. Medians 43.038→34.881 dB with MAE 1.135→2.729, I/P-only.
- [x] **Step 3: Define held-out set**
  Four real 30-frame 12-02 Gate 0 sequences paired with packet stats; marked historical,
  pre-Task-1 token fix, temporary validation only.
- [x] **Step 4: Record license and provenance**
  `.omp/design/restoration-b-data.md` and `.omp/report/2026-12-03/restoration-b/dataset-manifest.md`
  with machine manifest SHA-256 `8fb04488…` and local-only licenses.
- [x] **Step 5: Confirm the boundary**
  Scripts stay under `.omp/tools/restoration-b/`; generated data under gitignored `.omp/research/`.

### Task 4: Model candidates and loss ablation

**Files:**
- Create: `.omp/design/restoration-b-model.md`
- Create: `.omp/report/2026-12-03/restoration-b/loss-ablation.md`
- Scripts: `.omp/tools/restoration-b/train.py` (Python, PyTorch MPS or MLX on M2 Max; choose here)

**Interfaces:**
- Consumes: Task 3 manifest and a fixed evaluation split.
- Produces: chosen compact network shape, loss function, exported fp32 weights, and hard gates.

- [x] **Step 1: Specify network candidates**
  Screened 3-layer/16-channel and 4-layer/24-channel residual models; both stay within the fp16
  budget shape. NAFNet/SCUNet/Restormer were not first runtime choices.
- [x] **Step 2: Define loss arms**
  Compared Charbonnier, L1, and L1 + Sobel gradient/edge loss; no perceptual network was used.
- [x] **Step 3: Define hard gates**
  Text edge retention, stroke-invention limit, 3x3 overshoot, and scene4 30-frame stability gates
  are implemented in `evaluate_heldout.py`.
- [x] **Step 4: Run the ablation**
  Recorded PSNR/SSIM/MAE overall and by QP 22 vs 34/40, plus text ROI gradients and overshoot for
  Off, Classic+ClampedCAS, and each model.
- [x] **Step 5: Write the report**
  Nine converged models were compared in the shared probe domain. Clamp-First v3 ran three arms;
  visual arbitration and heldout safety terminated the 1x CNN path. See
  `.omp/report/2026-12-04/restoration-b/neural-v3-gates.md`.

### Task 4A: Weight export and Metal fp16 probe bridge — terminated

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
  Quantize fp32 weights to fp16 in `.omp/research/20261203-restoration-b/`; record a checksum and layer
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

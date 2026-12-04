# Neural Restoration v2 Experiment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development
> (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use
> checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild the Phase B 1x luma restoration experiment around layered upstream softening,
edge-first losses, and three explicit gates before any Metal fp16 runtime kernel is written.

**Architecture:** Offline Python/PyTorch data and training tools under `.omp/tools/restoration-b/`
generate a softened pilot dataset, train small residual CNNs, evaluate mixed-QP validation and four
heldout clips, and produce 1:1 visual strips through `EnhancementProbe`. Runtime CAS stays available
at default `0.0` as a comparison ruler; no product runtime changes are in this plan.

**Tech Stack:** Python 3.13.11, PyTorch, NumPy, OpenCV, FFmpeg/libx265, existing C++/Swift
`EnhancementProbe`, XCTest only for unrelated runtime checks.

**Spec:** `.omp/design/cas-disposition-and-neural-restart.md`

## Global Constraints

- SDR 1080p60 source only; limited-range BT.709 luma code `[16, 235]`, normalized `(code - 16)/219`.
- Persisted `SettingsDefaults.clampedCasStrength` is `0.0`; do not reintroduce default CAS cost.
- CAS runtime isolation, HUD state, and A/B key are already verified; this plan does not modify them.
- Existing QP bands remain `22 / 28 / 34 / 40`; no new source shots or motion seeds without a new gate.
- Do not delete the existing dataset; write the softened dataset and baselines to new directories.
- No commit, push, branch switch, or `master` checkout without explicit user authorization.
- All new AI artifacts stay under `.omp/` and `memory-bank/` per R23.
- No Task 4A Metal kernel unless Gate 3 passes visual arbitration.

## Review Focus

- Uniform heavy softening can overfit sharp HUDs: Task 1 tests banded sigma ranges and mean drop.
- Probe range mismatch can fake gains: Task 1 reruns `prepare_baselines.py` with strict error checks.
- Pixel L1 can force identity: Task 2 tests nonzero head init and high-frequency loss scales.
- Mixed-QP validation can silently collapse to QP22: Task 2 asserts all four QPs in validation.
- False strokes can pass PSNR: Task 2/3 keep text ROI and `<=4` code overshoot gates.

---

### Task 1: Layered softening dataset and Gate 1

**Files:**
- Modify: `.omp/tools/restoration-b/dataset_spec.py:91-96`
- Modify: `.omp/tools/restoration-b/build_pilot_dataset.py:120-147`
- Create: `.omp/tools/restoration-b/softening_gate.py`
- Test: `.omp/tools/restoration-b/tests/test_softening_gate.py`
- Report: `.omp/report/2026-12-04/restoration-b/neural-v2-gate1.md`

**Interfaces:**
- Consumes: `DEGRADATIONS`, `clip_seed(role, clip)`, `top1_gradient_2d(luma, roi)`.
- Produces: `softening_sigma(band_name: str, seed: int) -> float`,
  `degrade(clip_dir: Path, band: dict, seed: int) -> list[Path]`,
  `softening_gate.py --manifest PATH --baselines PATH --output PATH` with exit status.

- [x] **Step 1: Write failing tests for banded sigma**

Create `test_softening_gate.py` asserting:

```python
self.assertLessEqual(softening_sigma("light", 7), 0.40)
self.assertGreaterEqual(softening_sigma("light", 7), 0.30)
self.assertLessEqual(softening_sigma("severe", 7), 1.10)
self.assertGreaterEqual(softening_sigma("severe", 7), 1.00)
self.assertEqual(softening_sigma("heavy", 7), softening_sigma("heavy", 7))
self.assertLess(softening_sigma("light", 7), softening_sigma("medium", 7))
self.assertLess(softening_sigma("medium", 7), softening_sigma("heavy", 7))
self.assertLess(softening_sigma("heavy", 7), softening_sigma("severe", 7))
```

- [x] **Step 2: Run the test to verify it fails**

Run: `python3 -m unittest .omp/tools/restoration-b/tests/test_softening_gate.py -v`
Expected: FAIL because `softening_sigma` is missing.

- [x] **Step 3: Add banded sigma contract**

In `dataset_spec.py`, add:

```python
SOFTENING_SIGMA = {
    "light": (0.30, 0.40),
    "medium": (0.60, 0.70),
    "heavy": (0.80, 0.95),
    "severe": (1.00, 1.10),
}
```

Implement `softening_sigma(band_name, seed)` deterministically from the band's closed interval.

- [x] **Step 4: Apply luma-only blur before HEVC**

Change `degrade(clip_dir, band, seed)` so GT Y bytes are converted to `float32`, blurred with
`cv2.GaussianBlur` using `softening_sigma(band["name"], seed)`, then rounded with `np.rint`,
clipped to `[16, 235]`, and cast to `uint8` before NV12 assembly. Keep chroma neutral bytes and
all `-color_range tv -colorspace bt709` inputs unchanged. Update the caller to pass
`clip_seed(role, clip)`.

- [x] **Step 5: Add a failing Gate 1 assertion**

Add a test that a synthetic sharp edge with `sigma=1.0` has `top1_gradient_2d` drop between
`0.15` and `0.25` after blur + QP22. If the first Gate 1 run falls just outside that interval,
calibrate `SOFTENING_SIGMA` once from measured monotonic per-band results, then lock the dataset.
Do not weaken the interval or use one uniform severe sigma.

- [x] **Step 6: Create the Gate 1 checker**

`softening_gate.py` loads manifest GT/degraded Y pairs, computes `top1_gradient_2d` on normalized
limited luma using `TEXT_ROIS` per pair, and writes JSON with per-band drops and mean drop. Gate 1
passes only when mean drop is `[0.15, 0.25]`, band drops are monotonically ordered by sigma, and
no band uses the severe sigma. One documented calibration of the sigma intervals is allowed
before the dataset is locked.

- [x] **Step 7: Build new data without deleting old data**

Add a `--root` argument to `build_pilot_dataset.py`; run it with
`--root .omp/research/20261203-restoration-b/dataset-softened`. Keep SHA overlap zero across splits.

- [x] **Step 8: Rerun baselines and verify CAS still helps**

Run `prepare_baselines.py --manifest .../dataset-softened/dataset.json --output
.../task4-baselines-softened --frames-per-pair 2`. Gate 1 also requires mean `edgeCasProbe` greater
than `edgeOffProbe` and less than `edgeGt` on validation.

- [x] **Step 9: Write Gate 1 report**

Record command lines, per-band gradient drops, CAS edge gain, dataset manifest SHA, zero SHA
overlap, and GO/STOP. STOP means no training and a report to the user.

Task 1 outcome: Gate 1 PASS after one sigma calibration. Report:
`.omp/report/2026-12-04/restoration-b/neural-v2-gate1.md`. Locked dataset:
`.omp/research/20261203-restoration-b/dataset-softened-calibrated`.

### Task 2: Edge-first loss sweep and Gate 2

**Files:**
- Modify: `.omp/tools/restoration-b/train.py:117-159,391-412`
- Modify: `.omp/tools/restoration-b/evaluate_heldout.py:62-85`
- Modify: `.omp/tools/restoration-b/tests/test_train_contract.py`
- Create: `.omp/tools/restoration-b/gate2.py`
- Test: `.omp/tools/restoration-b/tests/test_gate2.py`
- Report: `.omp/report/2026-12-04/restoration-b/neural-v2-gate2.md`

**Interfaces:**
- Consumes: softened manifest plus baselines from Task 1.
- Produces: `ResidualCNN("base5")`, `compute_loss(pred, target, "l1_highfreq", weight)`,
  `evaluate_heldout.py --dataset PATH`, and `gate2.py --runs DIR --output PATH`.

- [x] **Step 1: Write failing architecture/loss tests**

Assert `ResidualCNN("base5")` has five total 3x3 convolutions including the 1-channel 24-channel
body followed by the output head; assert head weight standard deviation is in `(0, 0.05)` and bias
is zero; assert `l1_highfreq` at weight `0.0` equals L1 and at weights `0.5 / 1.0 / 2.0` is
strictly larger on a synthetic edge.

- [x] **Step 2: Run tests to verify they fail**

Run: `python3 -m unittest .omp/tools/restoration-b/tests/test_train_contract.py -v`
Expected: FAIL for missing `base5`, missing `l1_highfreq`, or zero-init head.

- [x] **Step 3: Implement the model and loss changes**

Add `base5` with five total 3x3 conv layers, matching the existing `base` convention: four
24-channel body convolutions plus the output head. Replace zero head init with
`nn.init.normal_(weight, 0.0, 0.01)` and zero bias. Normalize Sobel and Laplacian kernels to unit
gain by dividing each by `4.0`; add Laplacian to the high-frequency loss and expose `--loss
l1_highfreq --gradient-weight VALUE`. Keep existing losses unchanged.

- [x] **Step 4: Verify mixed-QP validation**

Use existing `select_validation_pairs`; keep the test asserting QP set `{22, 28, 34, 40}`.
Add a test that `validate_full` consumes all `text_roi` entries from the manifest, including
validation HUD ROI `(1140, 250, 780, 300)`.

- [x] **Step 5: Add dataset override to heldout evaluation**

Change `evaluate_heldout.py` to accept `--dataset PATH` and use it instead of the module-level
dataset path. Default remains the existing dataset so prior commands still work.

- [x] **Step 6: Run the controlled sweep**

Six runs only: `base` and `base5`, with `--loss l1_highfreq --gradient-weight 0.5 / 1.0 / 2.0`.
Use `--epochs 25 --steps 100 --batch 16 --patch 128 --lr 5e-4 --device auto --seed 7
--patience 10 --val-frames 4 --eval-frames 8 --full-eval`, plus Task 1 manifest and baselines.

- [x] **Step 7: Define and test Gate 2**

`gate2.py` passes a run only when `bestEpoch >= 3`, shipped-checkpoint validation gain over epoch 1
is `>= 0.001`, all four heldout gates in `heldout.json` are true, heldout provenance matches the
run checkpoint, and minimum heldout `edgeModelVsOff >= 1.01`. Test with synthetic JSON that fails
each condition.

- [x] **Step 8: Write Gate 2 report**

List all six runs, validation trajectories, heldout gates, overshoot maxima, text ROI behavior, and
the selected candidates. STOP means no Gate 3 and a report to the user.

Task 2 outcome: Gate 2 STOP; all six runs converged but failed local overshoot. Report:
`.omp/report/2026-12-04/restoration-b/neural-v2-gate2.md`. Gate 3 is not started.

### Task 3: Gate 3 visual arbitration and handoff

**Files:**
- Modify: `.omp/tools/restoration-b/evaluate_heldout.py:148-154`
- Create: `.omp/report/2026-12-04/restoration-b/neural-v2-gate3.md`
- Evidence: `.omp/research/20261203-restoration-b/neural-v2-gate3/`

**Interfaces:**
- Consumes: Gate 2 candidate weights, heldout clips, CAS probe cache.
- Produces: four 1:1 strips named `scene1-hud`, `scene2-saturated-ui`, `scene3-dark`,
  `scene4-motion`, each showing Off / Classic+CAS / Model at native pixel scale.

- [ ] **Step 1: Ensure strips are native 1:1**

Keep `crop_strip` output at raw pixel scale; add a test that the strip width is
`3 * cropWidth + 16` because the current layout has two 8 px separators. Assert no resize filter
is applied; an alternative no-separator layout must update both code and assertion together.

- [ ] **Step 2: Generate strips for each Gate 2 candidate**

Run `evaluate_heldout.py --weights CANDIDATE --dataset .../dataset-softened --probe-cache
.../task4-heldout-probe-cache --output .../neural-v2-gate3/CANDIDATE` for each candidate.

- [ ] **Step 3: Human arbitration**

Ask the user to compare the four strips. Gate 3 passes only if a candidate is visibly crisper than
Classic+CAS with no false strokes and no obvious texture damage. If no candidate passes, stop the
1x Neural attempt and do not start Task 4A.

- [ ] **Step 4: Write Gate 3 report**

Record candidate names, strip paths, user verdict, and decision. If Gate 3 passes, write a separate
Task 4A plan for the Metal fp16 kernel; do not implement it in this plan.

## Self-Review

- Spec coverage: CAS default stays off; degradation is banded; baselines are rerun; loss is
  edge-first; three gates are explicit; Metal is deferred until visual pass.
- Type consistency: signatures match existing `degrade`, `top1_gradient_2d`, `ResidualCNN`,
  `compute_loss`, `validate_full`, and `evaluate_heldout` call sites.
- Review focus: each listed failure mode owns a test or a numeric gate above.
- Execution method: native, as previously selected by the user. Stage 1 starts only after this
  plan is confirmed.

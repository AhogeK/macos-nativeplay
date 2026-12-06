# Neural v2 Gate 1 report

Date: 2026-12-04 · Status: PASS, GO to Gate 2

## Decision

Gate 1 passed after one allowed sigma calibration. The calibrated dataset is locked for Gate 2:

- Dataset: `.omp/research/restoration/restoration-b/dataset-softened-calibrated`
- Baselines: `.omp/research/restoration/restoration-b/task4-baselines-softened-calibrated`
- Gate JSON: `.omp/research/restoration/restoration-b/dataset-softened-calibrated/gate1.json`
- Manifest SHA-256: `67b3e67c3924227e61b5f60fcda72b85a45f365e310be0a363f7dc561bc671fb`

Do not rebuild this dataset before Gate 2 finishes.

## What changed

- Added banded upstream-softening sigma ranges to `.omp/tools/restoration-b/dataset_spec.py`.
- Added luma-only `soften_luma()` in `.omp/tools/restoration-b/build_pilot_dataset.py`.
  It converts to `float32`, applies `cv2.GaussianBlur`, then uses `np.rint(...).clip(16, 235)`
  before NV12 assembly.
- Added `softening_gate.py` to measure 2D top-1% gradient drops and CAS baseline ordering.
- Fixed `prepare_baselines.py` to read Y files relative to the supplied manifest root;
  previously it silently used the old dataset root. Added red/green test
  `tests/test_prepare_baselines.py`.
- Added `--root` and `--force` to the dataset builder so the old dataset is not deleted.

## Root-cause note

The first Gate 1 run looked invalid because baselines read the old dataset: `off/gt` edge gap was
only about 2.8% while raw Y showed about 29%. The cause was the module-level `DATASET` constant in
`prepare_baselines.py`. After the manifest-root fix, Off/CAS/GT baselines came from the softened
dataset.

## Sigma calibration

Initial ranges were `light 0.30–0.40 / medium 0.60–0.70 / heavy 0.80–0.95 / severe 1.00–1.10`.
The first valid Gate run gave mean drop `0.2908`, monotonic by band but outside `[0.15, 0.25]`.
A blur-only sigma sweep was measured on validation GT; then the single allowed calibration was
applied:

|Band|Final sigma|Measured gradient drop|
|---|---:|---:|
|light|0.35–0.40|0.0449|
|medium|0.47–0.53|0.1633|
|heavy|0.56–0.62|0.2479|
|severe|0.66–0.72|0.3184|

Mean validation drop: **0.1936** (`19.36%`), inside `[15%, 25%]`. Bands are monotonically ordered
and no band uses a uniform severe blur. No further calibration is allowed.

## CAS baseline on softened data

|Arm|Mean top-1% 2D gradient|
|---|---:|
|Off|0.2758|
|Classic + Clamped CAS|0.2906|
|GT probe|0.3632|

CAS is above Off and below GT, so the softened distribution still supports a CAS comparison arm.

Probe range errors stayed small: Off max `0.0040`, GT max `0.0036`, both below the `0.01` gate.

## Dataset integrity

- 100 pairs: 64 train, 32 validation, 4 heldout.
- Manifest SHA-256: `67b3e67c3924227e61b5f60fcda72b85a45f365e310be0a363f7dc561bc671fb`.
- GT SHA overlap train vs validation: `0`.
- Degraded SHA overlap train vs validation: `0`.
- Train GT uniqueness per clip: `13–16/16`; degraded uniqueness per clip: `57–64/64`.
- Validation GT uniqueness per clip: `16/16`; degraded uniqueness per clip: `64/64`.
- Some train clips still pan into letterboxed regions; pilot limitation remains documented.

## Verification

- Red/green tests added for banded sigma, float32 luma blur, Gate decision, and baseline root.
- Full Python suite passed: 30 tests (after the baseline-root test was added).
- Gate command exited `0` with `passed: true`.

## Next

Gate 2 may start only with this locked dataset and baselines. Six runs:
`base`/`base5` × high-frequency weight `0.5/1.0/2.0`, with unit-gain Sobel and Laplacian kernels
and small-variance residual-head init.

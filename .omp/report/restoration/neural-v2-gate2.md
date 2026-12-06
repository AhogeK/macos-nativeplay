# Neural v2 Gate 2 report

Date: 2026-12-04 · Status: STOP — no candidate passes Gate 2

## Decision

No model is released to Gate 3. All six runs converged and improved edge gradients, but every run
failed the hard local-overshoot gate (`<= 4` codes). Do not start Gate 3 visual strips or Task 4A
Metal fp16 work from this batch.

Gate JSON: `.omp/research/restoration/restoration-b/task4-training-v2/gate2.json`

## Precondition fix

`train.py` had the same implicit root problem as `prepare_baselines.py`. Fixed before training:

- `load_pairs` accepts a manifest path and resolves relative `.y` paths from its parent.
- `resolve_y`, `read_y`, and `cached_y` use `DATASET_ROOT`; cache is cleared on root change.
- Red/green test: `test_manifest_root_controls_y_loading`.
- Restored `BASELINES` constant after the root edit; red/green test:
  `test_default_baselines_path_is_defined`.

Every run used the locked manifest and baselines from `dataset-softened-calibrated` explicitly.

## First-run sanity check

`base-hf1.0` did not diverge:

- train loss `0.0337 -> 0.0333`;
- validation `37.758 -> 38.042 dB`;
- best epoch 16 (`38.067 dB`);
- shipped-checkpoint validation gain `+0.310 dB`.

Heldout edge ratios were positive (`1.112–1.152`) but overshoot was `22.29` codes. Continued the
remaining five runs because the plan gates, not hand tuning, decide candidates.

## Six-run summary

|Run|Best epoch|Val gain|Model probe PSNR|CAS probe PSNR|Model probe edge|Min heldout edge|Max overshoot codes|Gate 2|
|---|---:|---:|---:|---:|---:|---:|---:|---|
|base-hf0.5|16|0.357|37.887|37.618|0.3204|1.113|20.14|FAIL|
|base-hf1.0|16|0.310|37.866|37.618|0.3208|1.112|22.29|FAIL|
|base-hf2.0|16|0.296|37.806|37.618|0.3229|1.108|26.54|FAIL|
|base5-hf0.5|16|0.348|37.933|37.618|0.3237|1.109|17.54|FAIL|
|base5-hf1.0|16|0.295|37.877|37.618|0.3232|1.109|18.28|FAIL|
|base5-hf2.0|22|0.257|37.905|37.618|0.3316|1.120|21.72|FAIL|

Off probe PSNR was `37.428 dB`; CAS probe PSNR was `37.618 dB`. Model probe PSNR beat Off and CAS
in all six runs; the weakest CAS margin was `base-hf2.0` at `+0.188 dB`. The edge gains are real
but overshoot scales with them and ranges from `17.54` to `26.54` codes, or about `4.4–6.6×` the
hard limit.

## Gate conditions

Gate 2 passes a run only when:

- `bestEpoch >= 3`;
- validation gain from epoch 1 `>= 0.001 dB`;
- all heldout gates pass;
- minimum heldout `edgeModelVsOff >= 1.01`.

The first two conditions passed for all six. Text/no-softening, no-hallucination, and scene4
temporal gates also passed. Only local overshoot failed in every run.

## Heldout alignment

`evaluate_heldout.py` now accepts `--dataset`; all runs used:

- dataset `dataset-softened-calibrated`;
- CAS probe cache generated with `--cas-strength 0.5`;
- four heldout clips, each with `meta.json` checked for 420v (`875704438`).

No 420f metadata was accepted.

## Verification

- Full Python tool suite: 42 tests pass.
- `gate2.py` and `evaluate_heldout.py` have red/green coverage for the new root and report logic.
- No commit, push, Gate 3, or Task 4A work was done.

## Next options

1. Stop the 1x neural attempt here; record it as a negative result.
2. Design a new constrained experiment that limits overshoot before increasing edge gain, with a
   new approved plan. Do not tweak weights in place and rerun Gate 2 informally.

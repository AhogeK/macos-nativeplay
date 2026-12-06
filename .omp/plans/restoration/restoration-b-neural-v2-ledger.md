# SDD ledger — plan: .omp/plans/restoration/restoration-b-neural-v2.md

## Setup

- Execution method: native, user-confirmed.
- Worktree ruling: use current `develop` working tree — user explicitly asked to keep changes
  in the workspace and not commit until final decision. Cost if wrong: less isolation, mitigated
  by no commits and path-limited artifacts.
- Ledger location ruling: keep ledger under `.omp/plans/` because R23 forbids AI artifacts outside
  `.omp/` and `memory-bank/`. Cost if wrong: nonstandard Superpowers workspace path only.
- Spec: `.omp/design/restoration/cas-disposition-and-neural-restart.md`.
- Task 1 complete before this ledger; Gate 1 PASS with locked `dataset-softened-calibrated`.

## Pre-flight interface scan

- `train.py` consumes manifest pair paths through `load_pairs` -> `cached_y` -> `read_y`;
  Gate 2 supplies `dataset-softened-calibrated/dataset.json`. Ruling: fix all three to resolve
  paths from the manifest parent before training. Cost if wrong: silent training on stale data.
- `train.py` consumes `prepare_baselines.py` baselines JSON; Gate 1 fixed baseline manifest-root
  handling. Ruling: pass the calibrated baselines path explicitly to every Gate 2 run.
- `evaluate_heldout.py` consumes weights plus heldout dataset; Gate 3 needs the calibrated dataset
  explicitly. Ruling: add `--dataset` before Gate 2 numeric gates.

## Task 2 implementation

- Manifest-root fix complete: `load_pairs`, `resolve_y`, `read_y`, and `cached_y` now resolve from
  the supplied `--manifest` parent; `cached_y` is cleared on root change. Red test:
  `test_manifest_root_controls_y_loading` failed with `TypeError`, then passed.
- Ruling: `base5` means five total 3x3 convolutions including the 1-channel head, matching the
  existing `base` convention (four total). Body has four 24-channel convolutions. Cost if wrong:
  a larger model than the user intended; this keeps the stated 4-layer/5-layer comparison.
- High-frequency loss implemented with Sobel and Laplacian kernels divided by `4.0`; residual head
  initialized `normal(0, 0.01)`. Red tests failed on zero head and missing 4th `compute_loss`
  argument, then passed.

## Task 2 first run

- `base-hf1.0` completed 25 epochs without divergence: train loss `0.0337 -> 0.0333`, validation
  `37.758 -> 38.042 dB`, best epoch 16 (`38.067 dB`), val gain `0.284 dB`.
- Heldout edge ratios `1.143 / 1.138 / 1.112 / 1.152`; hard gates failed only on local overshoot
  (`22.29` codes max vs `<=4`). It is not a Gate 2 candidate.
- Ruling: continue the remaining five runs as planned; high edge gain with overshoot failure is
  expected input to candidate selection, not a reason to hand-tune this run.

## Task 2 completion

- Task 2: complete (tests: `42 Python tests` pass after final review fixes; first training run
  inspected before remaining five; Gate JSON generated).
- Six runs converged with validation gains `0.257–0.357 dB` and min heldout edge ratios
  `1.108–1.120`; all failed local overshoot (`17.54–26.54` codes vs `<=4`).
- Gate 2 candidates: none. Gate 3 and Task 4A are blocked.
- Ruling: STOP this 1x neural batch; changing the loss/clamp or rerunning weights requires a new
  approved plan. Cost if wrong: a potentially viable constrained variant is not tried now.

## Final review

- Final review: two independent reviewer agents (logic and consistency). No Critical findings.
- Fixed Important: Gate 2 gain now uses shipped best checkpoint; heldout provenance checked against
  run weights/config; baselines manifest must match training manifest; report CAS claim corrected;
  `validate_full` text-ROI coverage added; synthetic sharp-edge Gate 1 coverage added; locked
  dataset SHA-overlap test added; plan base5 and min-edge contracts reconciled.
- Final verification: 42 Python tests pass after all fixes; Gate 2 candidates remain none.
- Final: minor (deferred): Gate 1 report does not list exact rebuild/baseline/gate command lines.
- Final: minor (deferred): Gate 2 report links aggregate metrics but not per-epoch trajectories for
  all six runs.
- Final: minor (deferred): heldout root test covers helper functions, not full CLI argument parsing.

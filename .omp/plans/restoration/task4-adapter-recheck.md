# Plan: Task 4 route 1 recheck and CAS design Date: 2026-12-04 · Status: complete — design awaiting user review

## Objective

Withdraw the invalid Task 4 rejection, fix the probe adapter and validation-selection bugs, refresh
same-domain checkpoint metrics from existing weights, and write the short runtime design for
`Classic + Clamped CAS` in Native 1080p SDR. Runtime code is not in scope until that design is approved.

## Verified facts

- `base-l1` is effectively identity in direct Y (`psnr(model, off)=98.2759 dB`) but delta-free
  absolute `encode_probe_luma` yields `psnr(modelProbe, offProbe)=48.0082 dB`; the adapter has a
  systematic 0.002626 MAE against `offPng`.
- `task4-same-domain-v4b.json` reports OffProbe `39.3772`, CASProbe `39.0474`, best modelProbe
  `38.8822 dB`; that conclusion is invalid until the adapter is fixed.
- `select_validation_pairs` currently selects only QP22 pairs; mixed-QP validation is required for
  any future retrain.
- Existing weights remain under `.omp/research/restoration/restoration-b/task4-runs-v4b/runs/`.

## Affected files

- `.omp/tools/restoration-b/probe_luma.py`, `train.py`, tests.
- `.omp/report/restoration/loss-ablation.md`.
- `.omp/design/restoration/classic-clamped-cas-runtime.md` (new short runtime design).
- `.omp/plans/restoration/restoration-b-task4.md`, `memory-bank/state/activeContext.md`, `memory-bank/state/progress.md`,
  `memory-bank/state/decisions.md`.

## Steps

1. Write failing tests: delta adapter identity + clamp; validation sample spans all QP bands. [done]
2. Implement minimal fixes; run the full Python contract suite. [done]
3. Recompute existing 9 checkpoints in the corrected domain; update report, plan, memory. [done]
4. Write the runtime short design covering Native-only, pass isolation, strength control, HUD/budget;
   awaiting user approval before Swift code. [doc done]

## Success criteria

- Identity model maps to OffProbe with `0.000 dB` difference in a unit test.
- Mixed-QP validation test fails before and passes after.
- Refreshed report explicitly withdraws the prior adapter-based rejection.
- Runtime design is complete and approved before implementation starts.

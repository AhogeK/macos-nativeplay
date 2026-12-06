# SDD ledger — plan: .omp/plans/restoration/neural-v3-clamp-first.md

## Setup

- Execution method: native, user approved on 2026-12-04.
- Worktree ruling: use current `develop` working tree; user asked to keep all changes uncommitted.
  Cost if wrong: less isolation, but no git writes are authorized.
- Ledger location: `.omp/plans/` under R23; not the Superpowers default scratch directory.
- Spec: `.omp/design/restoration/neural-v3-clamp-first.md`.

## Pre-flight interface scan

- Task 1 produces `clamp_first.py` helpers; Task 3 consumes them via `train.py`. Ruling: helper
  signatures in the plan are authoritative. Cost if wrong: trainer integration churn.
- Task 1 writes `clampMode` into `weights.pt`; Task 3 evaluators consume it. Ruling: save
  `checkpoint["clampMode"] = args.clamp_mode` and load with `checkpoint.get("clampMode", "none")`.
  Cost if wrong: hard clamp silently disabled during inference.
- Task 2 produces per-arm validation overshoot metrics; Task 3 gate consumes them. Ruling: add
  `ringingModelVsGt` and `envelopeModelVsDegraded` to run metrics. Cost if wrong: gate cannot
  separate ringing from peak restoration.
- User ruling: `clamp-zero` envelope check allows `<= 0.001` codes for float32/OpenCV tolerance.
  Cost if wrong: a tiny numerical mismatch could fail an otherwise exact clamp.

## Outcome

- All three arms ran on the locked dataset with fixed `base5/hf0.5` settings. `clamp-zero`,
  `clamp-gated`, and `clamp-constant` all beat Off/CAS on validation probe PSNR and passed heldout
  edge/temporal gates, but all failed the absolute GT-relative ringing gate. Off/CAS baseline
  recomputation showed the same absolute envelope excess exists before the model, so that gate
  was not an attribution proof.
- Final ruling after 1:1 visual arbitration: terminate the 1x CNN path. `clamp-zero` offered no
  visible crispness jump over `Classic+CAS`; gated/constant created real heldout overshoot.
  No retrain, no contract rewrite, no Task 4A kernel.
- Evidence: `.omp/report/restoration/neural-v3-gates.md` and
  `.omp/research/restoration/restoration-b-v3/gt-baseline-overshoot.json`.

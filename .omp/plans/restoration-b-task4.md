# Plan: Task 4 model candidates and loss ablation Date: 2026-12-03 · Status: completed — prior rejection withdrawn after adapter audit

## Objective

Train a compact luma-only CNN on the Task 3 data contract, compare loss functions against Off and
Classic+ClampedCAS, and pass text/ringing/temporal hard gates before Task 4A weight export.

## Verified constraints

- Dataset v4 has 64 synthetic train and 32 validation pairs, 16 frames each, limited-range BT.709
  420v Y normalized by `(code - 16) / 219`; 24 distinct source shots plus four Gate 0 held-out clips.
- Held-out `meta.json` declares `pixelFormat=875704438` (420v), matching the SDR decoder path.
- Training yields exactly `steps * batch` random patches; cosine LR decays over all epochs;
  checkpoint threshold is `0.0005 dB`.
- Per-epoch validation samples one QP22 pair per scene and scores full-frame plus text-ROI PSNR.
- Off, CAS, GT, and model are compared in the shared probe domain. Baseline PNG positions are mapped
  back to original manifest frames.
- Isolated uv venv `/tmp/restoration-b-venv`: torch 2.15.0, numpy 2.5.5, OpenCV 5.1.0, MPS.

## Affected files

- `.omp/tools/restoration-b/`: dataset builder/spec, metrics, training, baseline and held-out probes,
  checkpoint evaluation, contract tests, requirements.
- `.omp/design/restoration-b-model.md`, `.omp/report/2026-12-03/restoration-b/loss-ablation.md`.
- Outputs only in gitignored `.omp/research/20261203-restoration-b/`.

## Steps

1. Rebuild dataset v4 with 16 train and 8 validation distinct shots, 16 frames each. [done]
2. Fix training contract: exact steps, cosine schedule, full-frame+ROI validation. [done]
3. Rebuild Off/CAS/GT same-domain probe baselines. [done]
4. Train 3 architectures x 3 losses to 25 epochs. [done]
5. Run four-clip held-out gates for the three Charbonnier candidates. [done]
6. Apply the route-1 decision gate; no Task 4A without a win over Off and CAS. [done]

## Risks and non-goals

- Four QP bands from x265 on still-image pans remain a proxy; zero hash overlap is verified, but
  real dark-band captures are still absent.
- Synthetic CAS lowers PSNR while raising gradients; held-out text and temporal gates were the
  arbiter, not synthetic PSNR alone.
- No Core ML/ANE, no Metal fp16 bridge, no runtime integration in this task.

## Success criteria

- All Python contract tests pass; every candidate has a checkpoint and metrics JSON.
- Validation report includes Off, CAS, QP split, text ROI gradient, and overshoot.
- Held-out report includes four clips, 1:1 crops, and scene4 30-frame temporal MAD.
- Hard gates are explicit; any failed gate rejects that candidate regardless of PSNR.

## Outcome

- Nine converged runs are under `.omp/research/20261203-restoration-b/task4-runs-v4b/runs/`.
- Corrected delta-domain PSNR: Off `39.3772 dB`, CAS `39.0474 dB`, models `39.2511–39.3774 dB`.
  Identity regressions (`base / l1`, `base / l1_gradient`) match Off exactly; Charbonnier arms are
  `0.087–0.126 dB` below Off. Prior absolute-adapter numbers `38.7841–38.8822 dB` are withdrawn.
- CAS keeps the highest text ROI edge gradient `0.36435`; best model `0.35496`; Off `0.35331`.
- Held-out: `base / charbonnier` and `wide / charbonnier` pass all stated gates; `tiny` fails
  max overshoot (`4.29` codes). Wide has a `scene1-hud` MAD of `1.154` and is not selected.
- Decision: Task 4A remains deferred. The prior rejection reason was invalid, but corrected metrics
  still show no material PSNR win over Off; proceed with Native Classic + Clamped CAS runtime A/B.
- Full evidence: `.omp/report/2026-12-03/restoration-b/loss-ablation.md`.

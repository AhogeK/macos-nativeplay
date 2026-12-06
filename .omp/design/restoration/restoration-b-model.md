# Design: Phase B luma restoration model

Date: 2026-12-03 · Status: completed — prior Task 4A rejection withdrawn after adapter audit

Plan: `.omp/plans/restoration/1080p-restoration-b.md` · Task 4: `.omp/plans/restoration/restoration-b-task4.md`

## Objective

Choose a compact luma restorer that could fit the Task 4A Metal fp16 budget while improving the
Task 3 data beyond Off and `Classic + Clamped CAS` without inventing text strokes, ringing, or
temporal instability.

## Model contract

- Input/output: single-channel normalized luma; no chroma enters the model.
- Residual form: `output = clamp(input + network(input), 0, 1)`.
- Only 3x3 convolutions; no BatchNorm; ReLU; zero-initialized last convolution so an untrained
  checkpoint is an exact identity.

| Name | Conv layers | Channels | Parameters |
|---|---:|---:|---:|
| `tiny` | 3 | 16 | 2,625 |
| `base` | 4 | 24 | 10,873 |
| `wide` | 6 | 32 | 37,601 |

Bigger kernels, attention blocks, NAFNet/SCUNet/Restormer were not first-stage candidates.

## Range and data contract

- Synthetic luma is limited-range BT.709: `normalized = (code - 16) / 219`.
- Held-out Gate 0 luma uses the same 420v normalization; the earlier 420f metadata was a fixture bug.
- Training uses `128x128` random crops, horizontal/vertical flips, and random 90-degree rotations.
- Per-epoch validation scores one QP22 pair per scene with the full frame plus that scene's text ROI.
  Center-crop validation was removed.

## Loss arms

| Loss | Definition |
|---|---|
| `charbonnier` | `mean(sqrt((pred - target)^2 + 1e-6))` |
| `l1` | `mean(abs(pred - target))` |
| `l1_gradient` | `L1 + 0.1 * (L1(sobel_x(pred) - sobel_x(gt)) + L1(sobel_y(pred) - sobel_y(gt)))` |

The gradient term compares output luma with clean GT, not the residual, so it penalizes lost or
invented edges. No learned perceptual network is used.

## Shared-domain adapter

`EnhancementProbe` writes SDR PNGs after `makeSDRForwardLut`. `probe_luma.py` inverts that curve;
`encode_probe_luma` sends model output through the same encode/quantize/decode path before scoring.
Off, CAS, GT, and model are therefore measured in one domain. A regression maps baseline PNG
positions back to original manifest frames; sampling frames 0 and 15 must not score PNG 1 against
manifest frame 1.

Validation fixtures use 420v metadata. Held-out overshoot is reported in 219-code limited-range
units, not 255-code full-range units.

## Metrics and gates

- PSNR, MAE, SSIM, 2D top-1% text-ROI gradient, local 3x3 overshoot, QP 22 vs 34/40.
- Held-out gates: edge ratio `0.98–1.35`, overshoot fraction `<= 0.005` and max `<= 4` codes,
  scene4 30-frame MAD ratio `<= 1.05`, plus 1:1 crop inspection.

## Outcome

- Nine 25-epoch runs completed. Charbonnier arms converge to non-identity weights; L1-only arms
  stay near identity.
- Shared-domain PSNR: Off `39.3772 dB`, CAS `39.0474 dB`, best model `38.8822 dB`.
- Shared-domain text edge: CAS `0.36435`, best model `0.35473`, Off `0.35331`.
- `base / charbonnier` and `wide / charbonnier` pass the written held-out gates; `tiny` fails
  overshoot at `4.29` codes. Wide has `scene1-hud` MAD `1.154`, so base is the stable comparison.
- The route-1 precondition requires a measured win over both Off and CAS. It is not met.
  **Task 4A is rejected**; keep `Classic + Clamped CAS` as the Task 5 baseline and do not spend the
  fp16 budget on this model family.

## Products

- Checkpoints and full metrics: `.omp/research/restoration/restoration-b/task4-runs-v4b/runs/`.
- Shared-domain metrics: `.omp/research/restoration/restoration-b/task4-same-domain-v4b.json`.
- Held-out gates and crops: `.omp/research/restoration/restoration-b/task4-heldout-v4c/`.
- Report: `.omp/report/restoration/loss-ablation.md`.
- No runtime wiring, Core ML, Metal bridge, or app dependency changes in this task.

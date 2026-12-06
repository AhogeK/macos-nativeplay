# Clamp-First v3 Gate 3 results

Date: 2026-12-04 · Status: complete · Outcome: **STOP, no candidate; terminate the 1x CNN path**

## Scope

Locked inputs: `dataset-softened-calibrated`, `task4-baselines-softened-calibrated`, fixed
`base5`, `l1_highfreq`, gradient weight 0.5, 25 epochs × 100 steps, batch 16, patch 128,
LR 5e-4 cosine, seed 7. No dataset, baseline, shader, or runtime changes.

Implementation: `.omp/tools/restoration-b/clamp_first.py`, `train.py`, `gate3.py`, and both
checkpoint evaluators. `weights.pt` persists `clampMode`; evaluators restore it via
`checkpoint.get("clampMode", "none")`. Evidence root:
`.omp/research/restoration/restoration-b-v3/`.

## Validation probe metrics

| Arm | PSNR Off | PSNR CAS | PSNR model | Edge model / GT | Ringing frac | Ringing max codes | Envelope max codes |
|---|---:|---:|---:|---:|---:|---:|---:|
| clamp-zero | 37.7633 | 37.9599 | 37.9878 | 0.28717 / 0.36106 | 0.03405 | 13.47 | 0.00000016 |
| clamp-gated | 37.7633 | 37.9599 | 38.1388 | 0.29474 / 0.36106 | 0.04353 | 15.76 | 3.7289 |
| clamp-constant | 37.7633 | 37.9599 | 38.1402 | 0.29475 / 0.36106 | 0.04431 | 15.79 | 3.7712 |

All three arms beat Off and CAS on validation probe PSNR. Zero clamps to the degraded envelope with
floating-point noise only; gated and constant keep the 4-code margin. Training progressed from
37.698 dB at epoch 1 to 38.020 dB at epoch 25, max 38.046 dB at epoch 16; no divergence.

## Heldout gates

| Arm | Edge ratio range | Overshoot max codes | Max overshoot fraction | Temporal MAD max | Pass |
|---|---:|---:|---:|---:|---|
| clamp-zero | 1.075–1.136 | 0.00000041 | 0 | 1.032 | no |
| clamp-gated | 1.094–1.141 | 4.000004 | 0.0372 | 1.044 | no |
| clamp-constant | 1.094–1.141 | 4.000004 | 0.0379 | 1.045 | no |

Hard gate detail is in `.omp/research/restoration/restoration-b-v3/gate3.json`. Heldout crop strips:
`runs/<arm>/crops/scene{1-hud,2-saturated-ui,3-dark,4-motion}-frame015-off-model-cas.png`.

## Final disposition

### Visual arbitration

I inspected the four `clamp-zero` 1:1 strips and the sampled `clamp-gated` strips. `clamp-zero`
and `Classic+CAS` are not qualitatively separable on text/HUD, saturated UI, dark gradient, or
motion: both improve edge definition over Off, but the middle Model panel shows no crispness or
texture jump over the right CAS panel. The gated/constant panels look harder at high-contrast
edges but are not visibly better; I did not see broad white/black bands, yet the 4-code margin is
not justified by the image. This matches the numerical delta: zero is only `+1.8%–3.3%` edge
gradient over CAS, and gated/constant only `+3.4%–4.3%` while hitting the hard envelope wall.

### Metric attribution correction

The earlier `0.034–0.044 / 13.47–15.79 codes` figures in the validation table are frame means;
`gate3.json` records the per-frame maximum `0.139–0.147 / 46.93 codes`. Those are different
aggregations, not contradictory measurements. More importantly, the absolute GT-envelope gate has
no Off/CAS baseline. A read-only recomputation over 64 validation frames
(`.omp/research/restoration/restoration-b-v3/gt-baseline-overshoot.json`) found:

| Reference | Mean fraction | Max frame fraction | Mean max codes | Max frame codes |
|---|---:|---:|---:|---:|
| Off vs GT | 0.0406 | 0.2034 | 15.49 | 72.27 |
| Classic+CAS vs GT | 0.0418 | 0.1917 | 15.84 | 73.91 |
| clamp-zero vs GT (model) | 0.0341–0.0443 | 0.1393 | 13.47–15.79 | 46.93 |

The softened GT already spreads energy outside the 3×3 GT envelope before the network acts, and
CAS/Off exceed the absolute gate by more than the model. Therefore GT-relative ringing cannot be
attributed to newly introduced ringing; the absolute `<=0.005 / <=8 codes` gate is not a valid
standalone STOP reason. The real heldout safety evidence remains: zero has `0` overshoot fraction
with zero envelope error; gated/constant have `0.92%–3.72%` fractions and reach the 4-code wall.

### Decision

Terminate the 1x lightweight CNN path. Do not relax the GT gate, do not retrain, and do not start
Task 4A or a Metal fp16 kernel. Within the 3×3 safety boundary, `Classic+CAS` already supplies the
visible edge gain at `+0.215 ms`; a CNN kernel would cost materially more for `2%–3%` additional
heldout gradient and no visual step change. Widening the envelope creates real overshoot without a
visible benefit. Keep the already verified CAS runtime with persisted strength `0.0`.


## Fixes made during execution

- `.omp/tools/restoration-b/train.py`: restored missing `load_probe_luma`,
  `map_model_to_probe_domain`, and `top1_gradient_2d` imports. The first two were absent in the
  initial v3 edit and caused `NameError` at final validation; `top1_gradient_2d` caused a second
  `NameError` in all three final evaluations. Checkpoints were retained; metrics were regenerated
  with `evaluate_checkpoints.py` against the locked calibrated dataset.
- `.omp/tools/restoration-b/evaluate_checkpoints.py`: added `--dataset`, calls `set_dataset_root`,
  writes per-run `metrics.json` with `clamp_mode`, so Gate 3 reads the same dataset as training.
- `.omp/tools/restoration-b/tests/test_train_contract.py`: added a regression test for the
  gradient-metric import.
- Full Python suite after fixes: 58 tests pass.

## Next step

Closeout only: commit the verified CAS runtime code and the Phase B research conclusions as two
local commits. No further neural training, no Task 4A kernel, and no push.

# Phase B Task 4 — loss ablation

Date: 2026-12-04 · Status: adapter bug fixed; prior rejection withdrawn; Native Clamped CAS next
Scope: 1080p60 SDR luma only

Design: `.omp/design/restoration/restoration-b-model.md` · Runtime design: `.omp/design/restoration/classic-clamped-cas-runtime.md`

## Withdrawn conclusion

The 2026-12-03 report said every checkpoint lost about 0.5–0.6 dB to Off in the shared probe domain
and rejected Task 4A on that basis. **That conclusion is withdrawn.** The absolute
`encode_probe_luma` adapter introduced a systematic error against `EnhancementProbe`'s `offPng`: an
effectively identity checkpoint was `98.2759 dB` from Off in direct Y but only `48.0082 dB` from
OffProbe after absolute encoding (MAE `0.002626`). The adapter, not the model, caused the reported
loss.

The adapter now maps the model's encoded delta onto the real probe Off reference:

```python
np.clip(off_probe + (encode(model) - encode(degraded)), 0.0, 1.0)
```

A unit test requires an identical model to map to OffProbe with zero difference; another requires
the result to stay in `[0, 1]`. `select_validation_pairs` now spans all four QP bands, so a future
retrain cannot select only near-lossless QP22 weights. No checkpoint was retrained for this refresh.

## Current decision

Keep Task 4A deferred, but for the correct reason: after fixing the adapter, Charbonnier checkpoints
are `0.087–0.126 dB` below Off in PSNR and L1 arms are within noise of Off. CAS is still `0.330 dB`
below Off in PSNR while holding the best text-edge gradient. PSNR alone cannot select the visually
sharper arm. The next step is the low-cost, already-measured `Classic + Clamped CAS` runtime A/B in
Native 1080p SDR, not another training run.

## Dataset and training contract

- Dataset v4: 24 distinct Tears of Steel shots (16 train / 8 validation), 16 frames per shot, four
  x265 QP bands, plus four Gate 0 held-out clips. Two high-seed train clips pan into letterboxed
  source regions; 13/16 GT frames and 14–15/16 decoded frames are unique. This is a pilot limitation.
- Training: 25 epochs x 100 exact steps, batch 16, `128x128` random crops, flips and rot90,
  LR `5e-4` cosine, seed 7, patience 25, MPS.
- Per-epoch validation uses one full 1080p pair per scene and QP band, with the scene text ROI.
  Center-only validation is gone.
- Held-out metadata uses 420v; overshoot uses 219-code limited range; baseline PNG positions map
  back to original manifest frames.

## Refresh: same-domain validation

`v4c` uses the corrected delta adapter on the existing nine checkpoints. Off and CAS are unchanged;
model numbers are the corrected values.

| Run | Params | Best epoch | Off probe | CAS probe | Model probe | Model edge | Direct model |
|---|---:|---:|---:|---:|---:|---:|---:|
| `tiny / charbonnier` | 2,625 | 21 | 39.3772 | 39.0474 | 39.2525 | 0.35444 | 39.6995 |
| `tiny / l1` | 2,625 | 1 | 39.3772 | 39.0474 | 39.3770 | 0.35347 | 39.6298 |
| `tiny / l1_gradient` | 2,625 | 23 | 39.3772 | 39.0474 | 39.3748 | 0.35482 | 39.6387 |
| `base / charbonnier` | 10,873 | 17 | 39.3772 | 39.0474 | 39.2905 | 0.35479 | 39.6383 |
| `base / l1` | 10,873 | 3 | 39.3772 | 39.0474 | **39.3772** | 0.35332 | 39.6295 |
| `base / l1_gradient` | 10,873 | 2 | 39.3772 | 39.0474 | **39.3772** | 0.35331 | 39.6298 |
| `wide / charbonnier` | 37,601 | 24 | 39.3772 | 39.0474 | 39.2511 | 0.35496 | 39.6859 |
| `wide / l1` | 37,601 | 1 | 39.3772 | 39.0474 | 39.3673 | 0.35336 | 39.6298 |
| `wide / l1_gradient` | 37,601 | 19 | 39.3772 | 39.0474 | 39.3774 | 0.35414 | 39.6313 |

Edges: Off `0.35331`, CAS `0.36435`, best model `0.35496`. The identity regression is visible in
`base / l1` and `base / l1_gradient`: model probe PSNR equals Off exactly.

## Held-out hard gates

| Clip | `base / charbonnier` | `tiny / charbonnier` | `wide / charbonnier` |
|---|---|---|---|
| Gate | edge / max overshoot / MAD |
| `scene1-hud` | 1.006 / 1.79 / 1.000 | 1.007 / 3.63 / 1.022 | 1.005 / 1.35 / 1.154 |
| `scene2-saturated-ui` | 1.006 / 1.87 / 1.002 | 1.006 / 3.54 / 0.959 | 1.004 / 1.25 / 1.011 |
| `scene3-dark` | 1.006 / 1.77 / 1.001 | 1.008 / 3.26 / 0.990 | 1.006 / 1.20 / 1.024 |
| `scene4-motion` | 1.008 / 1.96 / 1.004 | 1.009 / 4.29 / 0.981 | 1.005 / 2.14 / 0.990 |
| All stated gates | pass | fail (overshoot) | pass |

## Reproduce

```sh
python3 .omp/tools/restoration-b/build_pilot_dataset.py
python3 .omp/tools/restoration-b/prepare_baselines.py --force --frames-per-pair 2
python3 .omp/tools/restoration-b/evaluate_checkpoints.py --weights <checkpoint> --device cpu \
  --output <json>
python3 .omp/tools/restoration-b/evaluate_heldout.py --weights <checkpoint> \
  --probe-cache <cache> --device mps --output <dir>
python3 -m unittest discover -s .omp/tools/restoration-b/tests -v
```

## Evidence

- Corrected same-domain metrics: `.omp/research/restoration/restoration-b/task4-same-domain-v4c.json`.
- Invalid prior metrics: `.omp/research/restoration/restoration-b/task4-same-domain-v4b.json`.
- Checkpoints and full metrics: `.omp/research/restoration/restoration-b/task4-runs-v4b/runs/`.
- Held-out: `.omp/research/restoration/restoration-b/task4-heldout-v4c/`.
- No runtime Swift, shader, dependency, or master-branch file changed in this adapter refresh.

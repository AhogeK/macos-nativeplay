# Phase B Task 4 — diagnostic audit

Date: 2026-12-03 · Status: factual diagnostic only · Scope: Task 4 ablation artifacts

This file records three read-only checks requested before choosing a next route. It does not
retract or confirm the Task 4 decision by itself.

## 1. Training history and effective step count

`train.py` records the parsed arguments in each run's `metrics.json.config`. The two ablation runs
used:

```text
--arch base --loss charbonnier|l1_gradient
--epochs 10 --steps 100 --batch 16 --patch 128
--lr 0.0005 --seed 7 --patience 10 --eval-frames 4 --device cpu
```

`--patches-per-frame` was not passed; the recorded default is `2`.

The dataset has 16 train pairs x 10 frames = 160 frames. With `patches_per_frame=2` and
`batch=16, drop_last=True`, `PatchDataset` yields `320 / 16 = 20` batches per epoch. `--steps 100`
is only an upper bound, so each epoch performed **20**, not 100, gradient updates. Ten epochs gave
**200** updates total.

`ResidualCNN` zero-initializes the residual head. `best_score` starts at `-inf`, so epoch 1 is
always retained first; later epochs must beat it by more than `0.002 dB` to replace it.

### `base24_charbonnier_ablation`

Best epoch `1`, best validation `39.091315833358074`.

| Epoch | Train loss | Val PSNR |
|---:|---:|---:|
| 1 | 0.00909908 | 39.091316 |
| 2 | 0.00907960 | 39.091345 |
| 3 | 0.00885947 | 39.091311 |
| 4 | 0.00904610 | 39.091342 |
| 5 | 0.00918581 | 39.091691 |
| 6 | 0.00912427 | 39.091457 |
| 7 | 0.00875218 | 39.091338 |
| 8 | 0.00920888 | 39.091495 |
| 9 | 0.00872003 | 39.091364 |
| 10 | 0.00873352 | 39.091520 |

Epoch 5 is `0.000375 dB` above epoch 1, below the `0.002 dB` update threshold. Train loss stays
around `0.0087–0.0092`; validation stays within `0.00038 dB`. There is no collapse curve that would
prove classic overfitting, but 200 updates is far too few to claim convergence.

### `base24_l1_gradient_ablation`

Best epoch `1`, best validation `39.09149335003873`.

| Epoch | Train loss | Val PSNR |
|---:|---:|---:|
| 1 | 0.01561404 | 39.091493 |
| 2 | 0.01551846 | 39.091326 |
| 3 | 0.01513295 | 39.091287 |
| 4 | 0.01549337 | 39.091349 |
| 5 | 0.01577527 | 39.091340 |
| 6 | 0.01561211 | 39.091334 |
| 7 | 0.01493486 | 39.091398 |
| 8 | 0.01580372 | 39.091108 |
| 9 | 0.01485915 | 39.091379 |
| 10 | 0.01484337 | 39.090935 |

Epoch 1 is the actual maximum here. Train loss is flat/noisy, and validation is flat. These
histories show an under-trained near-identity model; they do not separate slow convergence from
overfitting on four static shots.

The validation screen used center `192x192` crops from frames 0 and 5 of each pair, not the
per-scene `text_roi`, exactly as reviewed.

## 2. Held-out range metadata

All four `dataset/heldout/*/meta.json` files declare:

```json
"pixelFormat": 875704422
```

`875704422` is `420f` full-range. `evaluate_heldout.py` therefore normalizes held-out luma with
`code / 255` for all four clips.

Current runtime code differs: `Sources/PS5Stream/HEVCDecoder.swift:77-82` requests
`kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` (`420v`) for SDR. The design file
`.omp/design/restoration/1080p-restoration-design.md:15,27` also states `420v`. The historical held-out fixture
metadata is therefore inconsistent with the decoder contract. This check cannot decide whether the
bytes are truly full-range or whether the fixture script wrote the wrong FourCC.

## 3. Probe Off PNG round-trip

Using `probe_luma.py` on `baselines.json.offPng` and comparing with directly read degraded Y over
the same four sampled frames per pair (64 frames total):

| Quantity | Result |
|---|---:|
| Off PNG vs direct Y PSNR | `50.3925 dB` |
| Off PNG vs direct Y MAE | `0.565` codes |
| Off PNG vs GT PSNR | `38.7163 dB` |
| Direct Y vs GT PSNR in Task 4 report | `39.1302 dB` |

The 8-bit PNG + inverse-LUT path lowers Off-vs-GT PSNR by `0.414 dB` relative to direct Y. Therefore
the reported CAS-versus-Off gap is not measured on the same input path and includes probe
quantization/transfer error.

## 4. CAS neutral-chroma claim

The review's headroom reading is correct. In `Sources/RenderShaders/ClampedCasShaderSource.swift`
the per-channel min/max are identical for neutral gray, so:

```text
minDelta = lo - center
maxDelta = hi - center
```

This is the full local luma headroom, not zero. The previous statement in the model design and loss
report that neutral chroma leaves "no headroom" is wrong and must be corrected before any decision.
CAS lowering PSNR on the synthetic validation set still needs a clean, same-path measurement; the
current comparison cannot attribute it solely to Classic smoothing or to edge over-sharpening.

## Immediate reporting consequence

The current "STOP neural path" recommendation was based on an under-trained near-identity model,
an Off/CAS evaluation-path mismatch, and an incorrect CAS headroom explanation. It is not a valid
final decision. No route is selected here.

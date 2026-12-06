# Phase B Task 3 — dataset manifest (review-fixed v3)

Date: 2026-12-03 · Status: delivered for review · Scope: 1080p60 SDR limited-range luma

Design: `.omp/design/restoration/restoration-b-data.md` · Plan: `.omp/plans/restoration/1080p-restoration-b.md`

Machine manifest: `.omp/research/restoration/restoration-b/dataset/dataset.json`

SHA-256: `8fb0448814afd6b9cd2ce94e0f52c2244adea65bfb5518f38db42fd9a298f22c`

## Delivered set

| Role | Entries | Frames per clip | Source |
|---|---:|---:|---|
| train | 16 | 10 | selected Tears of Steel 4K PNG shots + role-specific overlays |
| validation | 16 | 10 | disjoint shots and pan/overlay seeds from train |
| heldout | 4 | 30 | 12-02 historical Gate 0 PS5 dumps with packet stats |

425 files, about 874 MB, all under gitignored `.omp/research/restoration/restoration-b/dataset/`.
Manifest version 3 adds `pilot_limits`, `text_rois`, and per-pair `text_roi`.

## Corrections in this round

1. GT no longer converts to limited-range YUV before the overlay. Crop and Lanczos stay in
   full-range RGB; the overlay uses `format=rgb`; exactly one final
   `scale=in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p` produces limited-range Y.
2. The rawvideo encoder input now declares `-color_range tv -colorspace bt709 -color_primaries
   bt709 -color_trc bt709` before `-i`.
3. HUD white now reaches `235` (was `218`) and the black lift is gone (was `34`, now `16` at the
   measured floor).
4. PSNR is now implemented once in `metrics.py` as `20 * log10(219 / rmse)` with float64 inputs;
   MAE is reported alongside it. The previous PSNR values are withdrawn.
5. Text detection ROIs are recorded per split/scene; validation HUD text is no longer outside the
   default Task 2A ROI.
6. The design now marks this as a pilot for pipeline validation and initial ablation, not a Task 5
   benchmark.

## Source split

| Scene | Train shot | Validation shot | GT hash overlap | Degraded hash overlap |
|---|---|---|---|---|
| `hud_text` | `04_thom_newspaper.png` | `18_celia.png` | 0 | 0 |
| `saturated_ui` | `09_capt_thom_djengis.png` | `21_scientists_church.png` | 0 | 0 |
| `dark_gradient` | `12_celia.png` | `01_thom_celia_bridge.png` | 0 | 0 |
| `motion_vegetation` | `23_barley_explosion.png` | `26_thom_robot.png` | 0 | 0 |

Every synthetic pair has 10 distinct degraded frame hashes. All four scenes retain zero
train/validation GT and degraded SHA-256 overlap.

## Limited-range and white-peak check

- GT and degraded raw Y are limited-range; observed range across 640 synthetic frames is `16..235`.
- `hud_text` GT white peak is `235` in both train and validation.
- `saturated_ui` GT white peak is `235` in both train and validation.
- Normalization is `(code - 16) / 219`, mapping `[16, 235]` to `[0, 1]`.

## Degradation bands

`libx265`, `veryfast`, explicit QP, no B frames, BT.709 `tv` range:

```text
bframes=0:rc-lookahead=0:b-adapt=0:scenecut=0:keyint=60:min-keyint=60:open-gop=0
-color_range tv -colorspace bt709 -color_primaries bt709 -color_trc bt709
```

Picture types are `{I, P}` only; no B frames.

## PSNR and MAE

PSNR is `20 * log10(219 / rmse)` on limited-range Y code values. MAE is mean absolute code error.
Both use 80 synthetic frames per band, computed only by `.omp/tools/restoration-b/metrics.py`.

| Band | QP | Median PSNR | Min | Max | Median MAE |
|---|---:|---:|---:|---:|---:|
| light | 22 | 43.038 dB | 41.518 | 45.151 | 1.135 |
| medium | 28 | 40.075 dB | 38.984 | 42.772 | 1.594 |
| heavy | 34 | 37.732 dB | 35.346 | 40.975 | 2.092 |
| severe | 40 | 34.881 dB | 31.702 | 38.480 | 2.729 |
The earlier `21.805 / 18.375 / 15.280 / 13.261 dB` values are withdrawn. Their one-off script
read 8-bit Y with `np.fromfile(..., dtype=np.int16)`, merging adjacent byte pairs into signed
16-bit samples and overflowing when squaring them. The PSNR expression itself was algebraically
correct; the input decoding was not. Current `metrics.py` reads uint8 codes and casts to float64
before differencing. The flattened QP slope is a pilot-content property: the constant 7/11 px pan
lets x265 predict most P residue with one global motion vector.

## Frame alignment

Frame offset `0` is the unique best alignment for every QP 22 train clip. Shifted comparisons are
11–22 dB worse, ruling out a one-frame pairing error:

| Scene | Offset 0 PSNR | Next-best shift | Gap |
|---|---:|---:|---:|
| `dark_gradient` | 41.774 | 30.350 | 11.424 dB |
| `hud_text` | 43.167 | 22.585 | 10.582 dB |
| `motion_vegetation` | 44.115 | 21.940 | 22.175 dB |
| `saturated_ui` | 42.869 | 23.510 | 19.359 dB |

The PSNR unit test compares a `+10` and a `-10` code error against a known `20 * log10(219 / 10)`
value, so unsigned-byte underflow cannot enter the reported residual.

## Text ROIs

Task 4 text gates must use these split/scene ROIs, not the default Task 2A `(40, 60, 900, 300)`.
Each rectangle is derived from the overlay alpha bounds plus the 0..60 px horizontal motion.

| Role | Scene | ROI `(x, y, w, h)` |
|---|---|---|
| train | `hud_text` | `(120, 250, 800, 300)` |
| validation | `hud_text` | `(1140, 250, 780, 300)` |
| train | `saturated_ui` | `(160, 230, 1200, 360)` |
| validation | `saturated_ui` | `(300, 230, 1200, 360)` |

The same mapping is stored as `text_rois` and per-pair `text_roi` in `dataset.json`.

## Pilot limits

Four 4K stills per split are animated by a constant 7/11 px horizontal pan. The encoder can predict
much of each P frame with one global motion vector, and `12_celia.png` is not a guaranteed banded
8-bit dark source. This set is for pipeline validation and initial loss ablation only. If Task 4
shows a positive signal, expand shots, motion, and real dark-gradient captures before the Task 5
Clamped CAS duel.

## Color and metric contract

- GT and degraded frames are raw Y bytes; normalization is `(code - 16) / 219`.
- `metrics.py` uses the Task 2A 2D gradient: BT.709 luma from decoded RGB, 900x300 ROI at
  `(40, 60)`, absolute x/y differences, top 1% mean.
- Regression reproduces the fixed baseline: CAS `0.6081`, GT `0.7051`, four-decimal equality.
- Task 4/5 bar remains `Classic + Clamped CAS`: second pass `0.188–0.257 ms`, top1% `0.6081`.
- Text-stroke invention, local ringing beyond the 3x3 min/max, or worse 30-frame stability remain
  hard rejects before mean PSNR is considered.

## Gate 0 profiles

Packet bytes configure degradation shape only; they are not model inputs.

| Held-out clip | Scene | Frames | Median bytes | p90 bytes | Max bytes | NAL types |
|---|---|---:|---:|---:|---:|---|
| scene1-hud | hud_text | 30 | 619 | 817 | 841 | 1 |
| scene2-saturated-ui | saturated_ui | 30 | 1344 | 2361 | 3521 | 1 |
| scene3-dark | dark_gradient | 30 | 4802 | 9757 | 10061 | 1 |
| scene4-motion | motion_vegetation | 30 | 46228 | 80799 | 92695 | 1 |

These are 12-02 historical captures made before the Task 1 token-pairing fix; they are temporary
validation-only held-out data, not fresh captures from commit `38f285e`.

## Reproduction

```sh
python3 -m unittest discover -s .omp/tools/restoration-b/tests -v
swift .omp/tools/restoration-b/make_source_charts.swift \
  .omp/research/restoration/restoration-b/dataset/sources/overlays
python3 .omp/tools/restoration-b/build_pilot_dataset.py
python3 .omp/tools/restoration-b/audit_dataset.py
```

## Verification

- Dataset contract tests: 11 passed.
- Zero GT/degraded SHA-256 overlap for all four scenes; ten unique degraded hashes per clip.
- All GT and degraded Y bytes lie in `[16, 235]`; observed range `16..235`; HUD/UI peaks `235`.
- 2D gradient regression reproduces `0.6081` and `0.7051` to four decimals.
- Encoder check: four bands produce I/P-only frames, no B frames.
- Frame alignment: offset `0` wins for every scene; shifted comparisons are 11–22 dB worse.
- Held-out pairing: every frame bin has packet stats and SHA-256 in its `index.jsonl`.

## Provenance and license

- 4K shots: Blender Foundation “Tears of Steel”, CC BY 3.0,
  `(CC) Blender Foundation | mango.blender.org`; exact URLs are in `dataset.json`.
- Actors retain portrait/privacy rights; use is technical research only.
- Overlays, pan, and encoding transforms are locally generated.
- Real PS5 frames are local captures; validation only, do not redistribute.

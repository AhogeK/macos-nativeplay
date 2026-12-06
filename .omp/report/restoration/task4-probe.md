# Task 4 — offline restoration probe

Date: 2026-12-02
Status: chromaBicubic fixed; classic luma-only bilateral implemented. Full PSNR/SSIM, texture,
zero residual, GPU, and temporal pass. The as-written GT-gradient text gate is unmet because GT is
sharper than off; Task 5 stays blocked pending a gate decision.

Plan: `.omp/plans/restoration/1080p-restoration.md`
Evidence: `.omp/research/restoration/restoration-gate0/task4/`

## Correction after review

Three earlier claims are retracted or corrected:

- The first Gate 0 fixture was malformed. `FrameDump` writes Cb and Cr **side by side** in
  `frame-NNN-cbcr.pgm`; the converter concatenated that plane as if it were NV12 interleaved
  Cb/Cr. The first "classic/legacy lose the green selected-row indicator" conclusion is
  **retracted**; the converter now interleaves the plane.
- The earlier report called the missing `Left` vertical phase a secondary bug. That was wrong.
  `kCVImageBufferChromaLocation_Left` is left-sited horizontally and vertically centered; in
  normalised texture coordinates its centre is the midpoint between two luma rows. `Left` is
  `shiftX = +0.25`, `shiftY = 0`. The luma guidance must use a linear sampler so the two rows are
  averaged. No vertical shift is added.
- The earlier constant-chroma table listed classic/legacy row 308/310 as `(235, 217, 238)`, the
  same as row 309. That was a copy error. The measured rows 308/310 were `(146, 136, 148)` before
  the fix and remain `(146, 136, 148)` after it.

After the fixture correction, the true chroma at the selected row is about 134 (light magenta).
The `off` path still produced green at the luma edge; a constant-chroma fixture isolated the
cause to `chromaBicubic`: its luma weights collapse at high contrast and it returned chroma
`(0, 0)`. Classic/legacy use bilinear chroma and kept the correct colour; their luma differences
are separate.

## What was added

`Sources/EnhancementProbe/main.swift`:

- `--restore off|legacyClear|classic`, `--restore-strength 0...1`, `--repeat N`.
- A restore-only arm at `--scale 1`, with an `off` reference per frame.
- Per-frame GPU medians from `MTLCommandBuffer.gpuStartTime/gpuEndTime`; one warm-up, then `N`
  measured runs.
- 16F readback: max ULP, max 8-bit LSB-equivalent in the linear render target, and changed-channel
  count versus `off`.
- PNGs for `off` and the selected mode, plus `restore-metrics.json`.
- `--restore` rejects HDR input and any scale other than 1.

The chroma fix is in `Sources/RenderShaders/ClearShaderSource.swift`:

- `:105` samples the bilinear chroma base once: `linearC = chroma.sample(linear_s, chromaUV).rg`.
- `:125-128` replaces `c / max(wsum, 0.0001)` with `(c + eps * linearC) / (wsum + eps)`,
  `eps = 1e-4`.
- The 2x2 guide weights are `wx * wy * exp(...)`; every factor is non-negative, so there are no
  negative lobes to cancel. The blend is continuous: normal weights reproduce `c / wsum`, a
  collapsed weight reproduces `linearC`, and constant chroma is exact for every `wsum`.

`Tests/FramePlanningTests/ClearChromaRegressionTests.swift` has two cases: a 16x16 smoke case
(row 8) and a 1920x1080 case matching the probe fixture (row 309). The 1080p case failed pre-fix at
row 309 with `(33, 255, 0)` and passes post-fix; the 16x16 case failed with the same colour and
passes with `(244, 231, 246)`. Adjacent rows stay `(151, 138, 153)` and are asserted not to pick up
the white line's luma.

## Classic bilateral revision (2026-12-02)

`ClearShaderSource.swift` `classic` is now luma-only. It keeps `baseChroma`; the old
`restorationChroma` branch is removed. `restorationLuma` is a 3x3 range-weighted bilateral:
1-2-1 spatial weights, continuous `exp(-(d*d)/0.0006)`, and a continuous flat gate
`1 - smoothstep(0.003, 0.02, range)`. Strength 0 returns the center exactly; there is no hard
threshold in the kernel.

Post-revision measurements use five Gate 0 frames per scene and six HEVC frames:

| Scene | classic/off gradient | classic PSNR vs off | classic SSIM vs off | ΔGPU median / max |
|---|---:|---:|---:|---:|
| 1 HUD | 0.9943 | 62.81 dB | 0.99942 | 0.125 / 0.247 ms |
| 2 saturated UI | 0.9919 | 60.12 dB | 0.99886 | 0.118 / 0.242 ms |
| 3 dark | 0.9865 | 62.18 dB | 0.99918 | 0.116 / 0.125 ms |
| 4 motion | 0.9803 | 57.96 dB | 0.99805 | 0.114 / 0.127 ms |

HEVC versus 1080p GT: classic `29.7036–29.8092 dB` / `0.9706–0.9772`, off
`29.6912–29.7951 dB` / `0.9686–0.9760`. Classic is at least off on both metrics.

Scene1 row 309 remains green-free: off and classic both `(148.0, 134.6, 151.7)`, green-dominant
pixels `0`. Classic strength 0 is `0 ULP / 0 LSB` on five frames.

Text ROI, 900x300 at (40, 60):

| Mask | GT | off | classic | classic/off |
|---|---:|---:|---:|---:|
| whole ROI | 10.3459 | 9.4433 | 9.3154 | 0.9866 |
| top 9% edges | 76.2202 | 62.5198 | 62.5141 | 0.9999 |
| top 5% edges | 163.3756 | 131.0507 | 131.0508 | 1.0000 |
| top 1% edges | 247.7847 | 188.4470 | 188.4470 | 1.0000 |

The strongest text edges are preserved exactly. The whole-ROI average is lower because the filter
removes low-contrast ripples in flat areas, not because strokes soften. GT is much sharper than
off on these edges (top 1%: 247.78 vs 188.45); a denoiser cannot be `>= GT` or closer to GT than
off without adding sharpening/detail.

Thirty-frame scene4 temporal check: `mad_classic / mad_off = 0.985` (2.514 vs 2.553 mean; maxima
5.501 vs 5.575); edge correction mean `0.0377`, temporal change `0.0380`; the 8-frame contact
sheet shows no edge breathing. Cuts: `scene1-text-compare-final.png`,
`scene4-crop-compare-final.png`, `scene4-classic-contact-final.png`.

### Classic verdict

| Gate | Result |
|---|---|
| HEVC full PSNR/SSIM >= off | pass |
| Gate 0 scene4 texture not over-attenuated | pass (98.03% five-frame; 30-frame temporal stable) |
| Scene1 row 309 green 0 | pass |
| Zero residual 0 ULP / 0 LSB | pass |
| ΔGPU median < 1.5 ms | pass (max 0.247 Gate 0, 0.122 HEVC) |
| Strong-edge text not softened | pass (1.0000 vs off) |
| As-written text gate: classic >= GT and closer to GT than off | **unmet by a denoiser**; GT is sharper than off |

## Fixtures

Under `.omp/research/restoration/restoration-gate0/task4/` (ignored by Git):

- `chart4k.png`: **synthetic** 3840x2160 chart generated by `make-restore-chart.swift`
  (CoreGraphics/AppKit). It was not user-provided and is not a real 4K capture.
- `gt/`: 12 frames of 1920x1080 NV12, Lanczos downscale of the synthetic chart.
- `hevc/`: 12 frames of 1920x1080 NV12 after a VideoToolbox HEVC round-trip at 3 Mbps,
  `-realtime true`; a moving red box adds temporal prediction.
- `gate0-scene1...4/`: 30 corrected Gate 0 frames per scene. The PGM's side-by-side Cb/Cr planes
  are interleaved into NV12 by `make-restore-fixtures.py`; all four scenes are built.
- `const-chroma/`: two frames with constant Cb=Cr=134, Y=142 except a white line at row 309;
  this isolates `chromaBicubic`.

## Commands

```sh
swift build --product EnhancementProbe

# Regression test (red before the fix, green after it).
swift test --filter ClearChromaRegressionTests

# Post-fix Gate 0, four scenes, five frames each.
.build/debug/EnhancementProbe \
  --input .omp/research/restoration/restoration-gate0/task4/gate0-scene1 \
  --output .omp/research/restoration/restoration-gate0/task4/post-scene1-off \
  --scale 1 --limit 5 --stride 1 --restore off --repeat 5
# repeat per scene with --restore classic --restore-strength 0/1 and --restore legacyClear

# Synthetic HEVC, six frames.
.build/debug/EnhancementProbe --input .../hevc --output .../post-hevc-off \
  --scale 1 --limit 6 --stride 1 --restore off --repeat 5
# same with --restore classic --restore-strength 1 and --restore legacyClear

# Constant-chroma regression.
.build/debug/EnhancementProbe --input .../const-chroma --output .../const-off-fixed \
  --scale 1 --limit 1 --stride 1 --restore off --repeat 1
```

Quality versus GT is generated by `task4/measure-quality.py` into `task4/quality.csv`; the
pre-fix copy is `task4/quality-prefix.csv`.

## Results

### Zero residual (Gate 0 scene1, classic strength 0)

Five frames, classic versus off:

| max ULP | max LSB (linear 16F) | changed channels | PNG PSNR vs off |
|---:|---:|---:|---:|
| 0 | 0.000 | 0 | inf |

The PNG files are bit-identical. `mix(base, restored, 0)` is structurally exact after the chroma
fix as well.

### GPU budget

Gate 0, five frames per scene; medians and maxima across frames:

| mode | scene1 ΔGPU | scene2 ΔGPU | scene3 ΔGPU | scene4 ΔGPU | gate < 1.5 ms |
|---|---:|---:|---:|---:|---|
| classic strength 1 | 0.492 / 0.625 ms | 0.484 / 0.496 ms | 0.486 / 0.632 ms | 0.489 / 0.623 ms | pass |
| classic strength 0 | 0.291 / 0.493 ms | — | — | — | pass |
| legacyClear | 0.423 / 0.429 ms | 0.424 / 0.489 ms | 0.427 / 0.563 ms | 0.416 / 0.556 ms | pass |

Synthetic HEVC, six frames:

| mode | median / max ΔGPU | gate < 1.5 ms |
|---|---:|---|
| classic strength 1 | 0.480 / 0.494 ms | pass |
| legacyClear | 0.422 / 0.431 ms | pass |

`off` is about 0.26 ms. Short kernels make single-run timestamps noisy; the deltas, not the
absolute values, are the gate.

### Gate 0 four-scene quality

Frame 0 of each scene; PSNR/SSIM are versus the post-fix `off` PNG. `gradient` is the probe's
global mean gradient over five frames. `ΔGPU` is the five-frame median.

| scene | mode | PSNR vs off | SSIM vs off | gradient | ΔGPU |
|---|---|---:|---:|---:|---:|
| 1 HUD | off | — | — | 0.01396 | 0.000 ms |
| 1 HUD | classic s1 | 48.82 dB | 0.99499 | 0.01345 | 0.492 ms |
| 1 HUD | legacy | 47.92 dB | 0.98712 | 0.01686 | 0.423 ms |
| 2 saturated UI | off | — | — | 0.01732 | 0.000 ms |
| 2 saturated UI | classic s1 | 44.36 dB | 0.98710 | 0.01665 | 0.484 ms |
| 2 saturated UI | legacy | 44.14 dB | 0.98410 | 0.01948 | 0.424 ms |
| 3 dark | off | — | — | 0.00320 | 0.000 ms |
| 3 dark | classic s1 | 54.03 dB | 0.99703 | 0.00313 | 0.486 ms |
| 3 dark | legacy | 46.89 dB | 0.97599 | 0.00756 | 0.427 ms |
| 4 motion | off | — | — | 0.01805 | 0.000 ms |
| 4 motion | classic s1 | 46.13 dB | 0.98172 | 0.01550 | 0.489 ms |
| 4 motion | legacy | 49.09 dB | 0.98801 | 0.01897 | 0.416 ms |

Pre-revision, the 3x3 classic lowered the gradient in all four scenes; the bilateral section above
supersedes these numbers. Legacy raises it.

Row 309, x 200-500; 300-pixel sample mean. The true chroma is light magenta.

| mode | mean RGB | green-dominant px | classic strength 0 |
|---|---|---:|---|
| pre-fix off | (112.5, 150.9, 114.3) | 258 | — |
| post-fix off | (148.1, 134.7, 151.4) | 0 | — |
| post-fix classic s1 | (149.1, 134.3, 152.6) | 0 | identical to off |
| post-fix legacy | (149.2, 134.2, 152.8) | 0 | — |

### Constant-chroma proof

Input: Y=142 everywhere, Cb=Cr=134 everywhere, white line Y=235 at row 309. The 1080p probe value
at row 309 is `(235, 217, 238)` for every mode after the fix; rows 308/310 are `(146, 136, 148)`.
Before the fix, off was `(24, 255, 0)` at row 309; classic/legacy were `(235, 217, 238)`, and their
rows 308/310 were the same `(146, 136, 148)` as after it.

`ClearChromaRegressionTests` has a 16x16 case and a 1080p case with rows 308/309/310; both failed
pre-fix with white `(33, 255, 0)` and pass post-fix. The 16x16 case reads `(244, 231, 246)` at the
white row; adjacent backgrounds are `(151, 138, 153)`.

### Synthetic HEVC versus GT

Six frames; PSNR/SSIM are versus the 1080p GT. `text ROI gradient` is the 900x300 crop at (40, 60).

| mode | PSNR | SSIM | mean gradient | text ROI gradient |
|---|---:|---:|---:|---:|
| pre-fix off | 27.89–27.99 dB | 0.9636–0.9712 | 0.0133–0.0137 | — |
| off | 29.69–29.80 dB | 0.9686–0.9760 | 0.0134 | 9.462 |
| classic strength 1 | 29.54–29.63 dB | 0.9455–0.9497 | 0.0119 | 8.640 |
| legacyClear | 29.57–29.68 dB | 0.9554–0.9568 | 0.0164 | 10.677 |

The earlier +1.65 dB gap for classic was the off-path green bug, not classic quality. After the
fix, off is the best mode on both PSNR and SSIM; classic is lower on both, and its text ROI
gradient is about 9% below off. The separate luma-softening issue remains.

## Shader code locations

- `Sources/RenderShaders/ClearShaderSource.swift:95-130` — `chromaBicubic`.
  - `:117`: `float w = wx * wy * exp(-(d * d) / 0.0018);` (2x2, non-negative).
  - `:105`: `float2 linearC = chroma.sample(linear_s, chromaUV).rg;`
  - `:125-128`: continuous `(c + eps * linearC) / (wsum + eps)` fallback.
- `Sources/RenderShaders/ClearShaderSource.swift:250` — `cuv` adds only the horizontal shift:
  `float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);`
- `Sources/RenderShaders/ClearShaderSource.swift:103` — `lumaDelta = lumaUV - chromaUV`; the tap
  luma UV moves opposite the +0.25 chroma shift.
- `Sources/RenderShaders/ClearShaderSource.swift:115` — luma is sampled with `linear_s`, so the
  two luma rows around a vertically centred chroma sample are averaged.
- `Sources/RenderShaders/ChromaDebug.swift:23-26` — `Left` returns `0.25`; other locations return
  `0`.
- `Sources/PS5Stream/Renderer.swift:1292-1294` — `chroma: simd_float4(chromaShift, neutralChroma,
  0, 0)`; no vertical-shift field is used.
- `Sources/PS5Stream/FrameDump.swift:196-204` — Cb and Cr are written side by side; the PGM is not
  interleaved.
- CoreVideo `CVImageBuffer.h:106`: `kCVImageBufferChromaLocation_Left` is "horizontally co-sited
  with the left column of luma samples, but centered vertically." Its vertical offset is therefore
  `0`, not a missing phase.

## Root cause

1. **Chroma weight collapse (fixed).** At a high-contrast luma edge, `d` is large; with sigma
   `0.0018`, `exp(-(d*d)/0.0018)` underflows for all four taps. `wsum` becomes approximately zero,
   and the old `:124` computed `c / max(wsum, 0.0001)`, returning `(0, 0)` instead of the local
   chroma. Chroma `(0,0)` with high luma maps to saturated green. Example: Y=235, Cb=Cr=0 gives
   about `(34, 255, 0)`; the measured output was `(24, 255, 0)`.
2. **Phase (verified correct).** `Left` is horizontally left-sited and vertically centred; the
   shader's `shiftX=+0.25`, `shiftY=0`, opposite-sign `lumaDelta`, and linear luma sampler are
   correct. This was not a bug and no vertical shift is added. `chroma.z` remains unused/reserved
   for a future `TopLeft` location.
3. **Fixture bug (corrected).** `FrameDump`'s side-by-side Cb/Cr plane was concatenated as
   interleaved NV12. The converter now interleaves it; all four scenes are rebuilt. The corrected
   Gate 0 data still reproduced the off green, which is how the shader bug was isolated.

## Why classic and legacy agreed

Before the luma-only revision, both used bilinear chroma: classic's 3x3 `restorationChroma` on a
flat true-chroma row returned the centre sample, and legacy's `sampleEncodedRGB` uses the same
bilinear sample. After the revision classic uses `baseChroma` directly. The post-fix row means are
148.1 / 149.1 / 149.2, not an exact identity; the earlier exact-identity observation came from the
malformed side-by-side plane. The pre-revision luma differences were: classic lower, legacy higher.

## Verdict

| Gate | Result |
|---|---|
| GPU delta < 1.5 ms | pass (final classic max 0.247 Gate 0, 0.122 HEVC; 30f max 0.472) |
| Zero residual ≤ 1 LSB at strength 0 | pass (0 ULP / 0 LSB) |
| Chroma correctness / no green | pass: constant-chroma, regression test, scene1 row 309 |
| Classic full PSNR/SSIM vs GT | pass: 29.7036–29.8092 / 0.9706–0.9772, at least off |
| Scene4 texture not over-attenuated | pass: 98.03% five-frame; 30f temporal stable |
| Strong-edge text not softened | pass: top 1%/5% edges identical to off |
| As-written text gate (classic >= GT and closer than off) | unmet by a denoiser; GT is sharper than off |
| Task 5 readiness | blocked pending the gate-1 decision; not wired |

Task 5 remains blocked pending the gate-1 decision. Three of the four gates pass; the as-written
GT-gradient gate is incompatible with a denoiser on this fixture: top-1% edges are GT `247.78`,
off `188.45`, classic `188.45`. Option A is to revise the gate to strong-edge gradient `>= off`
(current passes) and start Task 5. Option B is to authorize a controlled sharpening/detail term
and re-run the same baseline; that risks ringing and synthetic overfit.

## Recommended next steps

1. Decide gate 1: strong-edge no-softening (Option A) or authorize edge detail (Option B).
2. If A, Task 5 can wire the current classic; if B, implement and rerun before wiring.
3. Keep `Left` at `shiftX=+0.25`, `shiftY=0`; reserve `chroma.z` for `TopLeft` only if needed.
4. Re-run the same four-scene and HEVC commands after any filter change.

## 4K source

The 4K chart is synthetic: `make-restore-chart.swift` draws it with CoreGraphics/AppKit. It was
not provided by the user and is not a real 4K capture. The `/tmp` copy of the script was removed;
the retained evidence copy is `task4/make-restore-chart.swift`.

## Limitations

- Gate 0 quality uses five frames per scene; scene4 temporal uses 30 frames. The fixtures contain 30.
- The synthetic HEVC fixture is a static chart plus one moving box at 3 Mbps, not PS5 content.
- GPU timestamps on sub-millisecond kernels are noisy; the medians are from one process.
- PSNR/SSIM versus GT uses the probe's 8-bit sRGB PNG against an ffmpeg-generated GT PNG; relative
  comparisons between modes are valid, absolute values are not.
- No real-console visual judgment; Gate A remains a user gate.

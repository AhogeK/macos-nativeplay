# AI perceptual enhancement: Gate A and Step 1 archive

Date: 2026-12-04 · Status: complete, no runtime implementation
Decision source: `.omp/plans/perceptual/ai-perceptual-gate-a.md`, `.omp/plans/perceptual/step1-heavy-1x-probe.md`.
Raw evidence remains in the ignored `.omp/research/perceptual/ai-perceptual-gate-a/`.

## Scope and decision

The user approved only an offline proof before any AI enhancement runtime work. Gate A measured the
full `1920x1080 -> 1920x1080` inference graph on this M2 Max; Step 1 then ran two heavy photoreal 1x
checkpoints on real PS5 heldout frames. No app source, settings, training, or Metal kernel changed.

The combined ruling is stop before perceptual training. MPSGraph has a narrow real-time envelope,
Core ML does not pass, and the heavy photoreal checkpoints do not produce a clean visible quality
ceiling over the shipped `Classic + Clamped CAS`. The existing `Off/Low/Medium/High` CAS option is
the final image-quality branch deliverable; it was already committed and synced to `master`.

## Gate A: compute boundary

Full graph contains colour handling, `PixelUnshuffle(2)`, residual body, `PixelShuffle(2)`, strength
blend, and HUD/text attenuation mix. 20 warmup and 300 steady frames per row. Gate: p50 `<= 6 ms`,
p95 `<= 8 ms`.

| Backend / shape | p50 ms | p95 ms | Result |
| --- | ---: | ---: | --- |
| MPSGraph 5x24 | 5.410 | 6.047 | PASS |
| MPSGraph 6x24 | 5.980 | 6.623 | PASS, narrow |
| MPSGraph 8x24 | 6.562 | 7.657 | FAIL p50 by 0.562 ms |
| MPSGraph 8x48 | 17.213 | 17.598 | bandwidth cliff |
| Core ML 8x24 ANE, best row | 9.163 | 11.002 | FAIL |

`MLComputePlan` placed the `8x24` graph on ANE cleanly, but the measured IOSurface/CVPixelBuffer path
was still too slow. Core ML input was `32BGRA`, not the app's exact `rgba16Float` contract; treat
these as framework benchmark numbers, not app timing. Additive frame estimates with Classic were
`6.400–7.552 ms` p50 for MPSGraph `5x24/6x24/8x24`; no end-to-end runtime integration was measured.

Weight search found one clean runtime-shape photoreal/game 1x candidate, `1x-GameSmooth_SuperUltraCompact`
(CC0, Compact 24x8), but it is an anti-alias cleanup model, explicitly not for TAA sources, and its
p50 misses the gate. Review refused a Gate B exception for it. Heavy weights were reserved for the
Step 1 offline ceiling probe only.

## Step 1: heavy photoreal 1x probe

Two checkpoints were tested with `spandrel==0.4.2` on PyTorch MPS, scale 1, no HUD mask, no temporal
fusion, no strength blend:

- `1x-SuperScale_SPAN`, SPAN, CC BY-NC-SA 4.0.
- `1xDeH264_realplksr`, RealPLKSR, CC-BY-4.0.

Input conversion was limited-range BT.709 `420v` to full-range RGB `[0,1]` with Left chroma siting.
The reconstructed Off luma matched the existing `EnhancementProbe` Off PNG with MAE `0.000886`,
which rules out a limited/full mismatch as the cause of the result. Four 30-frame real heldout
clips were used; `frame015` 1:1 strips and two 30-frame 60 fps videos were generated in the ignored
raw research directory.

Mean luminance gradient on the 1:1 strips:

| Scene | Off | Classic+CAS | SuperScale | DeH264 |
| --- | ---: | ---: | ---: | ---: |
| HUD text | 0.011904 | 0.013490 | 0.013343 | 0.014196 |
| Saturated UI | 0.020626 | 0.022361 | 0.022101 | 0.023507 |
| Dark UI | 0.005004 | 0.006239 | 0.006097 | 0.007669 |
| Motion | 0.033796 | 0.036397 | 0.035622 | 0.036309 |

Whole-panel adjacent-frame MAD after 8-bit MP4 encoding:

| Scene | Off | Classic+CAS | SuperScale | DeH264 |
| --- | ---: | ---: | ---: | ---: |
| HUD text | 0.106 / 1.617 | 0.111 / 1.745 | 0.109 / 1.627 | 0.115 / 1.613 |
| Motion | 2.226 / 4.950 | 2.248 / 5.011 | 2.283 / 5.051 | 2.332 / 5.144 |

Visual ruling: `SuperScale` tracks CAS and is sometimes softer on strong edges. `DeH264` raises edge
weight and darkens small text, especially in the dark UI scene, but reads as contrast/emphasis rather
than recovered detail; its motion temporal MAD is the worst of the four arms. No forged strokes or
severe icon corruption appeared, but neither checkpoint delivered a clean perceptual jump over CAS.

## Outcome

Do not start `5x24` LPIPS/PatchGAN self-training. Do not add an AI runtime option or Metal kernel from
this evidence. No commit of app code was made; only this report and its AI-only plan/script/memory
archive are eligible for a local `develop` commit.

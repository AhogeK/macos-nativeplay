# Task 2A — low-cost early-stop gate

Date: 2026-12-03 · Status: **GO to Task 3 with a recorded gap** · Scope: 1080p60 SDR only

Plan: `.omp/plans/restoration/1080p-restoration-b.md`
Evidence: `.omp/research/restoration/restoration-b/early-stop/`

## Arms

- `Off`: existing Phase A off path.
- `Classic`: Phase A luma bilateral plus grainless deband, strength `1.0`.
- `Classic + Clamped CAS`: Classic, then the separate `clampedCasFrag` 1080p pass, CAS strength `0.5`.

The second pass samples only the `clearfrag` `rgba16Float` output. It computes perceptual weights from
`sqrt(max(luma, 0))`, applies one shared RGB delta, and clamps every channel to the local 3x3
min/max. `strength = 0` is an exact identity (real-Metal regression).

## Commands

```sh
swift build --product EnhancementProbe
swift test --filter ShaderCompileTests

BASE=.omp/research/restoration/restoration-gate0/task4
OUT=.omp/research/restoration/restoration-b/early-stop
PROBE=.build/out/Products/Debug/EnhancementProbe
# Per fixture: off | classic | classicClampedCas, --scale 1 --limit 5 --repeat 5
# Stability: gate0-scene4, --stride 1 --limit 30 --repeat 1
python3 $OUT/measure.py
python3 $OUT/measure_stability.py
```

## 1:1 comparison

Three-arm crops: `gate0-scene1-compare.png`, `gate0-scene4-compare.png`, `hevc-compare.png`.
Four-arm crop with clean GT: `hevc-four-arm-compare.png` (GT | Off | Classic | Classic+CAS).

At 1:1 pixels, CAS raises small-edge contrast without visible ringing or stroke invention. Text and
HUD lines are tighter than Off/Classic but still visibly softer than the clean GT crop. This is a
gap, not a STOP result. Fast-motion crops show no ghosting or edge breathing; the row-309 green
indicator count is `0` for every arm.

## Metrics

Top-percentile luma gradients use the same 900x300 ROI at `(40, 60)` for every arm. Ratios are
CAS/Off. Five-frame temporal MAD is mean absolute luma change between consecutive frames.

| Fixture | Off top1% | Classic/Off top1% | CAS/Off top1% | CAS/Off top5% | CAS/Off top9% | Green row 309 |
|---|---:|---:|---:|---:|---:|---:|
| Gate0 scene1 (HUD) | 0.3546 | 1.000 | 1.099 | 1.050 | 1.029 | 0 / 0 / 0 |
| Gate0 scene2 (UI) | 0.3766 | 1.000 | 1.094 | 1.073 | 1.059 | 0 / 0 / 0 |
| Gate0 scene3 (dark) | 0.2982 | 1.000 | 1.067 | 1.011 | 1.004 | 0 / 0 / 0 |
| Gate0 scene4 (motion) | 0.2725 | 1.000 | 1.111 | 1.098 | 1.089 | 0 / 0 / 0 |
| HEVC fixture | 0.5561 | 1.000 | 1.093 | 1.044 | 1.036 | 0 / 0 / 0 |

HEVC versus clean GT (`gt-000.png`, ffmpeg PSNR/SSIM):

| Arm | PSNR | SSIM | Top1% gradient |
|---|---:|---:|---:|
| GT | — | — | 0.7051 |
| Off | 29.6976 | 0.968604 | 0.5561 |
| Classic | 29.7263 | 0.970293 | 0.5561 |
| Classic + Clamped CAS | 29.9663 | 0.970272 | 0.6081 |

CAS gains `+0.2397 dB` PSNR over Classic and `+0.001668` SSIM over Off, with SSIM effectively tied to
Classic (`-0.000021`). Its top1% gradient reaches 86.3% of GT versus 78.9% for Off; the remaining gap is
visible in the four-arm crop.

GPU medians (`MTLCommandBuffer.gpuStartTime/gpuEndTime`, five repeats):

| Fixture | Classic total | CAS clear (same run) | CAS second pass | CAS total |
|---|---:|---:|---:|---:|
| Gate0 scene1 | 0.866 ms | 0.863 ms | 0.188 ms | 1.017 ms |
| Gate0 scene2 | 0.861 ms | 0.860 ms | 0.254 ms | 1.112 ms |
| Gate0 scene3 | 0.874 ms | 0.869 ms | 0.252 ms | 1.065 ms |
| Gate0 scene4 | 0.858 ms | 0.858 ms | 0.257 ms | 1.115 ms |
| HEVC | 0.634 ms | 0.866 ms | 0.256 ms | 1.122 ms |

Medians are per frame across `--repeat 5`. Classic total and CAS clear come from separate processes;
the HEVC difference is GPU clock variation, not a negative second-pass cost. Use CAS clear as the
same-run comparator: the second pass adds 0.188–0.257 ms and total cost stays below 1.2 ms, far below
the 1.5 ms Classic and 4.0 ms neural budgets. The strict 3x3 clamp was kept instead of reducing taps
to chase the ~0.15 ms wish target.

Thirty-frame scene4 stability:

| Arm | Mean frame-to-frame luma MAD | Max | MAD relative to Off |
|---|---:|---:|---:|
| Off | 0.009728 | 0.021448 | 1.000 |
| Classic | 0.009422 | 0.020812 | 0.968 |
| Classic + Clamped CAS | 0.009680 | 0.021351 | 0.995 |

CAS stays below Off's temporal change; no flicker or oscillation was seen in the crop sequence.


## Review fixes applied

- `CopiedFrame` moved to `FramePlanning`: plane 1 copies both Cb and Cr channels, all reads use tight
  rows, row copy uses `memcpy`, and ten-bit `UInt16` containers shift right 6 in both the sequence
  and one-shot dump paths. A real padded 420v buffer test verifies full Cb/Cr; a raw ten-bit test
  verifies decoded codes 512 and 1023.
- `clampedCasFrag` clamps `sharpenedP` at zero before squaring. The pre-fix dark-center regression
  produced luma `0.0456` from a `0.0001` center; it now stays at or below `0.0003`.
- The decode token is created only after both buffer guards; CAS timing warms up once per fixture;
  evidence paths use `.omp/research/` after the AI-artifact consolidation.
- Existing-fixture image metrics are unchanged by the dark-edge fix; that case is covered by the
  dedicated Metal regression rather than these crops. GPU timings above were regenerated after the
  warm-up change.

## Patches

- Full updated Task 1–2A diff: `.omp/research/restoration/restoration-b/early-stop/task1-2-review-updated.patch`
  (1195 lines).
- Review-fix incremental diff: `.omp/research/restoration/restoration-b/early-stop/review-fixes-incremental.patch`
  (441 lines).

## Decision

**GO to Task 3, with the gap recorded.** Clamped CAS improves measured edge contrast and HEVC PSNR
but does not reach clean-GT crispness at 1:1, so the STOP branch is not triggered. Remaining gap:
top1% gradient `0.6081` versus GT `0.7051` on the synthetic HEVC fixture, with visible softness in
the four-arm crop.

No training, dataset generation, model code, or runtime work was started. The current user scope
ends at Task 2A; Task 3 needs a new go-ahead.

## Limitations

- GT is a clean 4K chart downscaled to 1080p, not a PS5 native frame; it bounds the synthetic HEVC
  fixture only.
- Gate 0 frames have no clean GT; their comparisons are relative to Off/Classic only.
- The `Native` app window was not re-opened for this gate; Task 0 carries the app-window attribution.

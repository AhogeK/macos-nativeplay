# Task 0: Softening attribution

Date: 2026-12-03 · Status: accepted · Scope: 1080p60 SDR only

## Inputs

- Off PNG: `.omp/research/20261202-1445-1080p-restore/task4/post-scene1-off/frame-000-off.png`
- Classic PNG: `.omp/research/20261202-1445-1080p-restore/task4/post-scene1-classic/frame-000-classic-s1.00.png`
- Native window: live `PS5Stream` at 13:31:06, title reports `native 1080p60 SDR classic · Native 1920x1080 | 1920x1080 -> 1920x1080`.
- Task 4 measurements: `.omp/report/2026-12-02/restoration-a/task4-probe.md`.
- Task 5 grainless-deband measurements: `.omp/report/2026-12-03/restoration-a/task5-wiring.md`.

## Method

Opened both PNGs in Preview with `View > Actual Size on All` (100% physical pixels). Inspected the
scene-1 top-left HUD/text ROI (`900x300` at `x=40,y=60`) at 1:1 and compared it with the live app
window at the same physical scale. The Native snapshot is a different moment in the same scene, so
it is qualitative; the Off/Classic pair is the exact same decoded frame.

## 1:1 observation

- Off and Classic have identical glyph geometry and stroke weight. No glyph shift, thinning, or
  new ringing is visible in Classic.
- Classic reduces flat-region banding relative to Off. The previously measured flat-region
  plateau fraction is `0.981 -> 0.911`, low-pass std (radius 8) `1.189 -> 1.142`, and high-pass
  std `0.105 -> 0.152` (about `0.15/255`). No synthetic grain was added.
- Native shows the same HUD geometry and line weight as the PNGs. There is no evidence that window
  fit/stretch or missing 1:1 scaling creates the residual softness in the PNG pair.

## Attribution

| Candidate | Verdict | Evidence |
|---|---|---|
| Window stretch / no-RCAS display path | Ruled out for this pair | Preview 100% actual-size; Off/Classic pixel geometry identical; Native geometry matches |
| Phase A Classic restoration | Ruled out as a softening source | Top1% gradient GT `247.7847`, Off `188.4470`, Classic `188.4470` (ratio `1.0000`); top5% `163.3756 / 131.0507 / 131.0508` |
| Pre-restoration chain (capture/HEVC, possibly PS5 upstream TAA or dynamic resolution) | Dominant remaining high-frequency loss | Classic preserves the decoded-frame strong edges exactly; GT still has ~24% higher top1% gradient |
| Grainless deband inside Classic | Slight flat-region texture increase, no edge softening | High-pass std `0.105 -> 0.152`; top5% unchanged within `0.0001` |

The available evidence cannot separate capture/HEVC loss from PS5 upstream softness: the GT image
used by Task 4 is a clean 4K source downscaled to 1080p, not a PS5 native 1080p frame. Both belong
to the pre-restoration chain and must not be attributed to Classic.

## Decision

- Continue to Task 1. The stop gate is satisfied; this report is written before any dataset or
  training work.
- Phase B quality target is local edge-contrast recovery bounded by the 3x3 min/max, not recovery
  of the full GT sharpness gap. Do not tune a CNN to chase a sharpness target that the source chain
  never delivered.
- Keep the `Classic` baseline unchanged. Record any future 1x gain as incremental over the decoded
  frame, not over the synthetic GT.

## Limitations

- The Native snapshot and the PNG pair are not the same frame; the Native comparison is qualitative.
- A held-out, token-paired capture from Task 1 is required before treating PS5 upstream softness as
  a separate quantified factor.

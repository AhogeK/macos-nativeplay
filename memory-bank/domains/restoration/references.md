# Restoration · References

## Current sources

- `Sources/FramePlanning/RestorationMode.swift`
- `Sources/FramePlanning/RestorationBudgetPolicy.swift`
- `Sources/FramePlanning/SettingsMigration.swift`
- `Sources/FramePlanning/ClampedCasPolicy.swift`
- `Sources/RenderShaders/ClampedCasShaderSource.swift`
- `Sources/PS5Stream/Renderer.swift`
- `Sources/PS5Stream/main.swift`
- `Tests/FramePlanningTests/ClampedCasPolicyTests.swift`
- `Tests/FramePlanningTests/RestorationBudgetPolicyTests.swift`
- `Tests/FramePlanningTests/ShaderCompileTests.swift`
- `Sources/EnhancementProbe/main.swift` (`--restore` probe arm)
- `.omp/tools/restoration-b/` (dataset spec, metrics, and pilot builder; develop only)
- `.omp/tools/restoration-b/metrics.py` (canonical PSNR/MAE and 2D gradient)
- `.omp/tools/restoration-b/audit_dataset.py` (PSNR, MAE, frame-offset, and Y-range audit)
- `.omp/tools/restoration-b/train.py`, `probe_luma.py`, `prepare_baselines.py`, `evaluate_heldout.py`

## Contracts

- Modes: `off`, `classic`, `neural` (hidden), `legacyClear` (internal).
- Shader values: `0=off`, `1=classic`, `2=legacyClear`; `neural` resolves 0; `restorationStrength` 0...1.
- Migration: absent -> off; `cleanup=true` -> classic; `cleanup=false` -> off; invalid -> off.
- HDR bypass: `RestorationMode.effective` returns off for `isTenBit`; `clearfrag` also returns early.
- CAS gate: effective Classic + Native + SDR + effective strength > 0; budget lock resolves mode to Off.
- CAS level keys `clampedCasStrength` and `clampedCasLastStrength`; `ClampedCasLevel` maps
  Off/Low/Medium/High to 0/0.25/0.5/1. `C` toggles Off to the last non-zero level (fallback Medium)
  and persists it. Default level is Off.
- Chroma regression: constant `Cb=Cr=134` plus a white luma line must stay magenta; green means
  the `chromaBicubic` fallback or `ClearChromaRegressionTests` is broken. `Left` is `shiftX=+0.25`,
  `shiftY=0`.

- Classic: `baseChroma`, 3x3 bilateral `exp(-(d*d)/0.0006)`, flat gate 0.003–0.02, then a grainless
  wide-tap `debandRGB`; grain is legacy-only. `restorationChroma` is removed.
- Dataset PSNR is `20*log10(219/rmse)` on code values; never quote ad-hoc PSNR. Text
  detection ROIs live in `dataset.json.text_rois`; the default Task 2A ROI does not cover
  validation HUD text.
- Task 4 model is a 3-5 layer / 16-32 channel residual CNN with no BatchNorm. Its STOP
  recommendation is withdrawn; see the Task 4 diagnostic report. Neutral-gray Clamped CAS has full
  local luma headroom, not zero headroom.

## Work products

- Plan: `.omp/plans/restoration/1080p-restoration.md`
- Design: `.omp/design/restoration/1080p-restoration-design.md`
- Gate 0 report: `.omp/report/restoration/gate0.md`
- Task 4 report: `.omp/report/restoration/task4-probe.md`
- Task 5 report: `.omp/report/restoration/task5-wiring.md`
- Dataset design: `.omp/design/restoration/restoration-b-data.md`
- Dataset manifest: `.omp/report/restoration/dataset-manifest.md`
- Machine dataset: `.omp/research/restoration/restoration-b/dataset/dataset.json`
- Task 4 model design: `.omp/design/restoration/restoration-b-model.md`
- Runtime CAS design: `.omp/design/restoration/classic-clamped-cas-runtime.md`
- Runtime CAS plan: `.omp/plans/restoration/native-clamped-cas-runtime-plan.md`

## Verification commands

- `swift test --filter 'Restoration|ShaderCompile|ClearChroma|OutputResolution|ClampedCasPolicy'`
- `swift build --product EnhancementProbe`
- `.build/debug/EnhancementProbe --input DIR --output DIR --scale 1 --restore classic --repeat 5`

# Restoration · Meta

## Boundary

This domain owns the SDR restoration mode contract, the `clearfrag` restoration primitives, and
the luma-guided chroma rules. HDR transfer handling and static text stability belong to
`hdr-pipeline`.

## Owned paths

- `Sources/FramePlanning/RestorationMode.swift`
- `Sources/FramePlanning/RestorationBudgetPolicy.swift`
- `Sources/FramePlanning/SettingsMigration.swift` (restoration key only)
- `Sources/RenderShaders/ClearShaderSource.swift` (restoration block)
- `Sources/PS5Stream/Renderer.swift` (`ClearUniforms`, `preRender`, budget lock)
- `Tests/FramePlanningTests/RestorationModeTests.swift`
- `Tests/FramePlanningTests/RestorationBudgetPolicyTests.swift`
- `Tests/FramePlanningTests/ShaderCompileTests.swift`
- `Sources/EnhancementProbe/main.swift` (`--restore` probe arm)
- `memory-bank/domains/restoration/**`

## Reading order

`meta.md` → `principles.md` → `scenarios.md` → `practices.md` → `references.md` → source.

## Verification baseline

Checked 2026-12-03 against `RestorationMode.swift`, `RestorationBudgetPolicy.swift`,
`ClearShaderSource.swift`, `Renderer.swift`, and the Task 4 probe. Mode/budget tests and
`ShaderCompileTests` pass; zero residual is 0 ULP on five Gate 0 frames.

## Known drift

- The live renderer passes `restorationMode`/`restorationStrength` only for Classic; live uniforms
  send `cleanup=0`. Off/HDR/budget-locked frames send mode 0 and strength 0.
- `restorationStrength=0` is measured at 0 ULP / 0 LSB on five corrected Gate 0 frames.
- `chromaBicubic`'s weight collapse is fixed with `(c + eps * linearC) / (wsum + eps)` and covered
  by `ClearChromaRegressionTests`; the Left phase is correct (shiftX=+0.25, shiftY=0), not missing.
- `Classic` is a luma-only 3x3 bilateral (`baseChroma`, `exp(-(d*d)/0.0006)`, flat gate 0.003–0.02)
  followed by a grainless wide-tap deband. Full PSNR/SSIM, HEVC, texture, and strong-edge text pass;
  Option A is accepted and Task 5 is wired.

## Unconfirmed

- Gate A live visual judgment; residual 8-bit banding is a visual check, not a blocker.
- Behavior in 120 Hz frame-generation mode follows the single `preRender` call site but is not
  measured.

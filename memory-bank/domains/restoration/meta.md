# Restoration · Meta

## Boundary

This domain owns the SDR restoration mode contract, the `clearfrag` restoration primitives, and
the luma-guided chroma rules. HDR transfer handling and static text stability belong to
`hdr-pipeline`.

## Owned paths

- `Sources/FramePlanning/RestorationMode.swift`
- `Sources/FramePlanning/SettingsMigration.swift` (restoration key only)
- `Sources/RenderShaders/ClearShaderSource.swift` (restoration block)
- `Sources/PS5Stream/Renderer.swift` (`ClearUniforms` and the `cleanup` bridge)
- `Tests/FramePlanningTests/RestorationModeTests.swift`
- `Tests/FramePlanningTests/ShaderCompileTests.swift`
- `memory-bank/domains/restoration/**`

## Reading order

`meta.md` → `principles.md` → `scenarios.md` → `practices.md` → `references.md` → source.

## Verification baseline

Checked 2026-12-02 against `RestorationMode.swift`, `SettingsMigration.swift`,
`ClearShaderSource.swift`, and `Renderer.swift`. `RestorationModeTests` and `ShaderCompileTests`
pass.

## Known drift

- The live renderer does not pass `restorationMode`; `Classic` still runs `debandRGB` through the
  `cleanup` alias.
- `restorationStrength=0` is structurally identity but has no GPU fixture measurement.
- Gate A has not run; text softness, flicker, and cadence are unconfirmed.

## Unconfirmed

- Whether the 3x3 soft-gated restoration improves the Gate 0 fixtures without text softening.
- Single-pass GPU cost of the classic branch (target < 1.5 ms at 1080p).
- Behavior in 120 Hz frame-generation mode (must not double restoration work).

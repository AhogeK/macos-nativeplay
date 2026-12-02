# Restoration · References

## Current sources

- `Sources/FramePlanning/RestorationMode.swift`
- `Sources/FramePlanning/SettingsMigration.swift`
- `Sources/RenderShaders/ClearShaderSource.swift`
- `Sources/PS5Stream/Renderer.swift`
- `Tests/FramePlanningTests/RestorationModeTests.swift`
- `Tests/FramePlanningTests/ShaderCompileTests.swift`

## Contracts

- Modes: `off`, `classic`, `neural` (disabled), `legacyClear` (internal).
- Shader values: `0=off`, `1=classic`, `2=legacyClear`; `restorationStrength` 0...1.
- Migration: absent -> off; `cleanup=true` -> classic; `cleanup=false` -> off; invalid -> off.
- HDR bypass: `cleaned = cleaning && !isTenBit`.
- Planned budget: single pass < 1.5 ms; total `preRender` < 16.7 ms; lock after 3 over-budget
  frames.

## Work products

- Plan: `.omp/plans/1080p-restoration.md`
- Design: `.omp/design/1080p-restoration-design.md`
- Gate 0 report: `.omp/report/2026-12-02/restoration-a/gate0.md`
- Evidence ledger: `.research/20261202-1445-1080p-restore/evidence.jsonl`

## Verification commands

- `swift test --filter RestorationModeTests`
- `swift test --filter ShaderCompileTests`
- `swift build --product EnhancementProbe`

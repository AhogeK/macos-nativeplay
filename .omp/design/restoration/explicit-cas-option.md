# Explicit CAS Option · Short Design

Date: 2026-12-04 · Status: approved by user · Scope: settings/state/keyboard only

## Intent

Make Clamped CAS visible as a normal option instead of exposing only a hidden strength slider and a
transient `C` bypass. The option must be readable, persistent, and understandable at default `Off`.

## Chosen approach

Add `ClampedCasLevel` (`off=0`, `low=0.25`, `medium=0.5`, `high=1.0`) in `FramePlanning`. Show a
permanent `CAS` popup in Settings, defaulting to `Off`; the note states Native Classic SDR scope.
`C` toggles between `Off` and the last non-zero level, falling back to `Medium`; it persists its
result. Remove the transient bypass concept and its note. The pass itself still runs only under
Native + Classic + SDR with a non-off level.

## Rejected approaches

- Checkbox plus slider: two controls need synchronization and still expose raw strength.
- New `Classic + CAS` Restoration mode: changes mode enum, effective-mode logic, budget lock,
  migration, and many existing tests for no UI benefit.
- Dynamic physical-pixel drawable: previously ruled out of this workstream.

## Constraints

- Existing `clampedCasStrength` key stays for compatibility; add `clampedCasLastStrength`.
- Unknown, negative, and >1 values clamp into a valid level; intermediate strengths snap to the
  nearest tier. Default level is `Off`; fallback last level is `Medium`.
- The settings row is always visible; only shader activation is conditional on Native Classic SDR.
- HDR, 1440p/4K, frame generation, and output scaling stay out of scope.
- Public README and settings note must agree on levels and `C` behavior.

## Files

- `Sources/FramePlanning/ClampedCasPolicy.swift`
- `Sources/FramePlanning/SettingsMigration.swift`
- `Sources/PS5Stream/Renderer.swift`
- `Sources/PS5Stream/SettingsPanel.swift`
- `Tests/FramePlanningTests/ClampedCasPolicyTests.swift`
- `README.md`
- `.omp/plans/restoration/explicit-cas-option.md`

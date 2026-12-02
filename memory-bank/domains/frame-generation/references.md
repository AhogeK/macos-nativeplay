# Frame Generation · References

## Current sources

- `Sources/FramePlanning/FrameGenerationPlan.swift`
- `Sources/FramePlanning/FrameGenerationSource.swift`
- `Sources/PS5Stream/FrameInterpolator.swift`
- `Sources/PS5Stream/Renderer.swift`

## Current contracts

- HEAD `25d058c` is the restored 1080p frame-generation baseline.
- `FrameGenerationPlan.realOnlyOutputCount(frameGenerationActive:)` returns 2 while frame
  generation is active; the renderer expands each real-only source frame to both display beats.
- The Unit 1 `realOnlyCooldownFrames` / `discardInFlight` fallback is not in the current source;
  it was rejected after producing a 90 fps plateau.
- The SDR 720p VT scaler is not in the current source; it produced green flicker and did not
  restore 120 fps.

## Archived evidence

- `.omp/report/archive/2026-12-01/`
- `.omp/report/archive/2026-11-30/frame-generation/`
- `.omp/design/archive/2026-12-01-hdr-frame-generation-design.md`

## Archived conclusion files

- `hdr-frame-generation-static-bypass-fix.md`
- `hdr-frame-generation-summary.md`
- `fix-step2-implementation.md`

These files explain iterations. They do not prove current source behavior.

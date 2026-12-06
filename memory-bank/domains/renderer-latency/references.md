# Renderer Latency · References

## Current sources

- `Sources/PS5Stream/Renderer.swift`
- `Sources/PS5Stream/FrameInterpolator.swift`
- `Sources/FramePlanning/FrameGenerationPlan.swift`
- `Sources/FramePlanning/ViewportScaling.swift`
- `Sources/RenderShaders/ClearShaderSource.swift`
- `Sources/RenderShaders/FsrShaderSource.swift`

## Archived research

- `.omp/research/archive/frame-generation/apple-frame-generation-latency.md`

## Archived reports

- `.omp/report/archive/renderer-latency/`
- `.omp/report/archive/renderer-latency/stage2-readytexture-low-latency.md`
- `.omp/report/archive/frame-generation/frame-generation-lock-read-cleanup.md`

## Known claim shape

The archived Apple memo uses claim IDs C1–C4 with confidence and disproof conditions. Preserve that form when adding new
latency claims.

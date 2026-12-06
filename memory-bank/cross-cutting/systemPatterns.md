# System Patterns

## Mode separation

Stream behavior is organized around explicit modes in `Sources/FramePlanning/StreamMode.swift`: `.vsync`, `.lowLatency`,
and `.frameGeneration`, labeled `VSync 60`, `Low latency`, and `Frame generation 60→120`. A mode decision must be
reflected in settings, renderer gating, frame planning, and user-facing text together.

## Renderer gating

`Sources/PS5Stream/Renderer.swift` owns low-latency presentation state and frame-generation activation. Low-latency
presentation and frame generation must not be described as the same mechanism. The current guard pattern disables
low-latency behavior when generation is active; verify exact lines before relying on them.

## Frame planning

`Sources/FramePlanning/FrameGenerationPlan.swift` and related sources own real-frame windows, interpolation decisions,
and queue limits. Queue depth is a latency budget, not merely a rendering detail.

## Image pipeline

HDR and SDR paths differ in bit depth and transfer handling. Do not collapse them into one abstract “color frame” for
reasoning about flicker or artifacts.

## SDR restoration

SDR restoration is a pre-scale branch in `Sources/RenderShaders/ClearShaderSource.swift`; HDR
returns before it. The renderer resolves `RestorationMode.effective` (SDR, requested Classic,
unlocked), sends `restorationMode`/`restorationStrength` only then, and runs it from the pre-render
queue at source cadence. Classic composes the luma bilateral with a grainless wide-tap deband;
legacy/offline keeps grain. A whole-`preRender` budget lock is one-way for the session.
Contract details: `memory-bank/domains/restoration/`.

## Dynamic viewport scaling
`ViewportScaling` computes exact drawable pixels, Fit/Zoom/Stretch rectangle, and UV crop.
Source-resolution textures stay at decoded size; only the final pass writes to the drawable.
SDR upscale uses FSR1 EASU+RCAS with SDR dither; HDR upscale uses EWA Lanczos; downscale uses
bilinear present. Clamped CAS is stored only. No fixed-resolution stage or default MetalFX path.

## AI knowledge flow

`AGENTS.md` binds behavior. `memory-bank/index.yaml` routes. Domain packs carry durable knowledge. `.omp/` carries work
products and archives. `.omp/tools/check-ai-boundary.sh` enforces the boundary.

## Pattern rule

Cross-cutting patterns belong in this file. Domain-specific rules belong in `memory-bank/domains/<domain>/`. Do not
duplicate a fact in both places.

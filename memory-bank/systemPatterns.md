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

## Native CAS second pass

`Sources/FramePlanning/ClampedCasPolicy.swift` gates the second pass on the effective restoration
mode, Native resolution, SDR, and a positive effective strength. `Renderer.swift` prebuilds the
pipeline, keeps the clear and CAS textures separate, submits the CAS encoder only in `preRender`,
and reports `classic+cas` only when that pass ran. The stored strength and transient `C` bypass are
separate; changing the slider or resetting clears the bypass. No fixed-resolution scaling stage is
part of this route.

## AI knowledge flow

`AGENTS.md` binds behavior. `memory-bank/index.yaml` routes. Domain packs carry durable knowledge. `.omp/` carries work
products and archives. `.omp/tools/check-ai-boundary.sh` enforces the boundary.

## Pattern rule

Cross-cutting patterns belong in this file. Domain-specific rules belong in `memory-bank/domains/<domain>/`. Do not
duplicate a fact in both places.

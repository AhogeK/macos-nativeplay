# Renderer Latency · Meta

## Boundary

This domain owns latency definitions, presentation queue semantics, VT pairing, and the relationship between low-latency
presentation and frame generation.

## Owned paths

- `Sources/PS5Stream/Renderer.swift`
- `Sources/PS5Stream/FrameInterpolator.swift`
- `Sources/FramePlanning/FrameGenerationPlan.swift`
- `memory-bank/domains/renderer-latency/**`

## Reading order

`meta.md` → `principles.md` → `scenarios.md` → `practices.md` → `references.md` → source and measurement.

## Verification baseline

Checked 2026-12-06. Fullscreen SDR FSR path reached 4112x2580: HUD GPU p95 2.89 ms
and present gap 8.3/8.3/8.3 ms; the user confirmed no banding. FI delta is unisolated.

## Known drift

Older reports sometimes equated FPS with latency. That is a known error.

## Unconfirmed

Whether current `preferredFrameLatency`, drawable count, and direct-to-display state produce a measurable gain needs
current A/B measurement.

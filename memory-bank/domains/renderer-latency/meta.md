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

Checked 2026-12-02. Historical real-device observation: SDR frame generation measured around 115–120 FPS with FI around
13.9–14.2 ms. Re-measure before treating as current.

## Known drift

Older reports sometimes equated FPS with latency. That is a known error.

## Unconfirmed

Whether current `preferredFrameLatency`, drawable count, and direct-to-display state produce a measurable gain needs
current A/B measurement.

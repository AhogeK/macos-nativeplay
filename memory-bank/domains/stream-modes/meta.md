# Stream Modes · Meta

## Boundary

This domain owns the semantics of VSync, Low Latency, and Frame Generation modes, including how settings,
renderer gating, frame planning, and user-facing text agree.

## Owned paths

- `Sources/FramePlanning/StreamMode.swift`
- `Sources/PS5Stream/SettingsPanel.swift`
- `Sources/PS5Stream/Renderer.swift`
- `Sources/FramePlanning/FrameGenerationPlan.swift`
- `memory-bank/domains/stream-modes/**`

## Reading order

`meta.md` → `principles.md` → `scenarios.md` → `practices.md` → `references.md` → current source.

## Verification baseline

Checked 2026-12-02 from the README rebuild and archived design reports. Reconfirm exact enum cases, settings rows, and
renderer guards in current source before editing.

## Known drift

Older reports describe combined low-latency interpolation behavior. That model was rejected; modes are now intentionally
separate.

## Unconfirmed

Current source line numbers are not stable enough to cite without re-reading.

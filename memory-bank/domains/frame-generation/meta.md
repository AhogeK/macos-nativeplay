# Frame Generation · Meta

## Boundary

This domain owns interpolation source handling, real/generated pairing, static bypass, queue behavior, and phase scope
for frame generation.

## Owned paths

- `Sources/FramePlanning/FrameGenerationPlan.swift`
- `Sources/FramePlanning/FrameGenerationSource.swift`
- `Sources/PS5Stream/FrameInterpolator.swift`
- `memory-bank/domains/frame-generation/**`

## Reading order

`meta.md` → `principles.md` → `scenarios.md` → `practices.md` → `references.md` → current source.

## Verification baseline

Checked 2026-12-02. Historical device observation: SDR latency did not improve from threshold-only changes; HDR motion
tearing was tied to raw-frame blending; static font flicker was tied to alternating proxy and native presentation.

## Known drift

Iterative full-diff reports superseded one another. Use domain conclusions and current source, not report ordering.
- 2026-12-05: high-buffer VTFRC runtime was STOPPED after live ghosting/judder/banding; cadence gates passed.

## Unconfirmed

Whether current source contains every historical fix must be verified before product claims.

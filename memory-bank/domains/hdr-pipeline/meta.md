# HDR Pipeline · Meta

## Boundary

This domain owns HDR bit depth, P010 proxy conversion, transfer-function tagging, static text stability, and HDR/SDR
regression boundaries.

## Owned paths

- `Sources/FramePlanning/FrameGenerationSource.swift`
- `Sources/PS5Stream/Renderer.swift`
- `Sources/RenderShaders/**`
- `memory-bank/domains/hdr-pipeline/**`

## Reading order

`meta.md` → `principles.md` → `scenarios.md` → `practices.md` → `references.md` → source and visual evidence.

## Verification baseline

Checked 2026-12-02. Historical findings: raw-frame blending caused motion tearing; alternating 8-bit proxy and native
10-bit output caused static font flicker.

## Known drift

Older reports tried several proxy transfer models. Do not treat the final report title as proof; verify the current
conversion code.

## Unconfirmed

Apple APIs do not document a guarantee that transfer tagging alone preserves perceptual luminance across bit-depth
changes. Treat tag-only fixes as hypotheses.

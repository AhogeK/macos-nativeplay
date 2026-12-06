# HDR Pipeline · Practices

## Conversion review

Read `FrameGenerationSource.swift` and the relevant shader source together. State the pixel format, transfer model, bit
depth, and chroma layout before changing code.

## Static bypass review

Define the stillness metric, enter threshold, exit threshold, and hold time. Verify with static text, slow camera
motion, and scene cut.

## Visual verification

Use deterministic crops and the same display conditions. Do not compare images from different scaling or capture paths.

## Report rule

Promote the final mechanism into this domain. Keep iteration screenshots and full diffs out of active memory.

## Upscaler research 2026-12-06

- chiaki-ng uses libplacebo EWA-high-quality plus optional FSR/FSRCNNX; do not assume it solves HDR text.
- FSR1 wants perceptual tone-mapped input and no UI; compare HDR EWA before changing transfer again.
- A/B and EWA sharp rejected; FSR luma-shoulder accepted after visual check.
- HDR parity needs controlled A/B; chiaki-ng has no proven HDR text fix and disables linear HDR scaling.
- FSR luma-shoulder candidate accepted; residual HUD softness is the composited-UI limit of FSR1.
- README CI badge follows the released tag, not the stale default-branch run.

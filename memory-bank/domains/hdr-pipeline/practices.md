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

# Restoration · Scenarios

## User selects Classic

`RestorationMode.effective` returns Classic only for SDR, requested Classic, and an unlocked budget.
`preRender` sends mode 1 and strength 1; the shader runs the luma bilateral plus the grainless
wide-tap deband on the 60 Hz decoded frame. `cleanup` is no longer a live selector.

## HDR stream

`isTenBit` makes `effective` return off and `clearfrag` returns after the base YCbCr→RGB conversion.
Do not add an HDR restoration path in Phase A.

## Old profile with cleanup=true

Migration maps it to `Classic`; a new profile maps to `Off`; an invalid stored value maps to `Off`.
The typed `restorationMode` value wins over the old boolean alias. Cover with `RestorationModeTests`.

## Offline comparison

`legacyClear` selects the old `debandRGB` plus grain path. It is for the probe and debug only; do
not expose it in the settings panel.

## Strength-zero check

Set mode 1 and strength 0; the output must equal off. Task 4 measured 0 ULP / 0 LSB and
bit-identical PNGs on five Gate 0 frames.

## Text or chroma regresses

Task 4 fixed the off-path bug: the old `chromaBicubic` fallback invented green at high-contrast
luma; the continuous bilinear blend keeps constant chroma magenta. Classic/legacy bilinear chroma
was correct. `Left` is shiftX=+0.25, shiftY=0. Classic's 3x3 bilateral keeps top-1%/5% text edges
identical to off; the whole-ROI average can drop when flat ripples are removed. GT is sharper than
off; do not gate on classic >= GT.

## Budget lock

After 3 consecutive whole-`preRender` frames over 16.7 ms, `RestorationBudgetPolicy` enters
`.degradedLocked`; restoration stays off for the session. It recovers only on a user mode change or
stream reconnect (`startStream`, busy retry, HDR switch). Never add off-state-time recovery.

## Dark gradients still band

Classic's grainless deband reduces flat plateaus but does not add dither. On an 8-bit display,
residual bands belong to the output stage; do not claim they are fixed. The fallback is ordered
dithering after scaling and RCAS, not more pre-scale restoration.

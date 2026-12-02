# Restoration · Scenarios

## User selects Classic

Read the current renderer before describing behavior. Today `cleanup = restorationMode != .off`,
so `Classic` runs the legacy `debandRGB` path. After Task 5 wiring it runs the restoration branch.
Do not claim the new branch is live before that wiring lands.

## HDR stream

`isTenBit` forces `cleaned = false`; `clearfrag` returns after the base YCbCr→RGB conversion. Do not
add an HDR restoration path in Phase A.

## Old profile with cleanup=true

Migration maps it to `Classic`; a new profile maps to `Off`; an invalid stored value maps to `Off`.
The typed `restorationMode` value wins over the old boolean alias. Cover with `RestorationModeTests`.

## Offline comparison

`legacyClear` selects the old `debandRGB` plus grain path. It is for the probe and debug only; do
not expose it in the settings panel.

## Strength-zero check

Set mode 1 and strength 0; the output must equal off. This is structural today; the Gate 0 fixture
LSB measurement belongs to Task 4.

## Text or chroma regresses

Check the luma probe offset, the gated return value, and whether the base path used
`chromaBicubic`. Do not fix by weakening the flatness threshold without fixture evidence.

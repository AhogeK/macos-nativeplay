# Restoration · Principles

1. Restoration is SDR-only. A 10-bit HDR frame returns before any restoration branch.
2. Public modes are `Off` and `Classic`; `Neural` is visible but disabled; `legacyClear` is an
   internal/offline mode and is never persisted by the UI.
3. The shader contract is `0=off`, `1=classic`, `2=legacyClear`; `restorationStrength` is 0...1.
4. `Classic` is a soft-gated 3x3 luma average plus luma-guided chroma repair. It must not use the
   `debandRGB` grain path.
5. `restorationStrength=0` must be bit-identical to `off` (the outer `mix` factor is 0).
6. Chroma guidance samples luma at the chroma sample's own position; one chroma texel spans two
   luma texels.
7. When a neighborhood fails the luma/range gate, return the base `chromaBicubic` result, not a raw
   bilinear sample.
8. Do not add a second strength control or a second persisted switch in Phase A.
9. Never run restoration on the output of another restoration or upscale pass; it is pre-scale only.

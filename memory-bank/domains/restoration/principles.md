# Restoration · Principles

1. Restoration is SDR-only. A 10-bit HDR frame returns before any restoration branch.
2. Public modes are `Off` and `Classic`; `Neural` is hidden until Phase B; `legacyClear` is an
   internal/offline mode and is never persisted by the UI.
3. The shader contract is `0=off`, `1=classic`, `2=legacyClear`; `neural` resolves 0;
   `restorationStrength` is 0...1.
4. `Classic` restores luma with a 3x3 range-weighted bilateral followed by a grainless wide-tap
   deband; chroma stays on the base `chromaBicubic` path. Strong text edges match off; full
   PSNR/SSIM is at least off; the accepted text gate is strong-edge `>= off`.
5. `restorationStrength=0` must be bit-identical to `off`: the outer `mix` is 0 and the deband is
   skipped.
6. Chroma guidance samples luma at the chroma sample's own position; one chroma texel spans two
   luma texels.
7. `Classic` uses `baseChroma` directly; it never modifies chroma. `chromaBicubic` blends
   continuously to the center bilinear chroma when its luma weights collapse; the regression test
   enforces it.
8. Do not add a second strength control or a second persisted switch in Phase A.
9. Never run restoration on the output of another restoration or upscale pass; it is pre-scale only.
10. The constant-chroma fixture (Cb=Cr=134 plus a white luma line) must stay magenta. Green means
    the `chromaBicubic` weight fallback is broken and the regression test fails.

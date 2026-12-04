# Restoration · Practices

## Keep the uniform layouts in sync

`ClearUniforms` is declared in the MSL string, `Renderer.swift`, and `EnhancementProbe/main.swift`.
Update all three on any field change; `ShaderCompileTests` compiles the MSL side but cannot catch a
Swift/MSL mismatch.

## Test entry points, not helpers

`ShaderCompileTests` asserts `clearfrag` is in `functionNames` and `restorationLuma` is not. Do not
call `makeFunction` on helpers; Metal does not expose them as entry points.

## Activation and budget

Task 5 wired Classic after the probe gates passed. Keep the guard order: `effective` first (SDR,
requested Classic, unlocked), then uniforms; a degraded lock must stay locked. The whole
`preRender` command-buffer time is the budget, not the single restoration pass.

## Verify the chroma geometry

One chroma texel is two luma texels in 4:2:0. `Left` is horizontally left-sited and vertically
centred: `shiftX=+0.25`, `shiftY=0`; sample luma with a linear sampler so the two rows are averaged.
Do not add a vertical shift for `Left`.

## Keep the SDR path honest

Do not route HDR through restoration to simplify the pipeline. HDR returns after the base
YCbCr→RGB conversion.

## Fall back when chroma weights collapse

`chromaBicubic` multiplies luma weights by `exp(-(d*d)/0.0018)` and uses the continuous
`(c + eps * linearC) / (wsum + eps)` blend, `eps=1e-4`. At high contrast it degrades smoothly to
the center bilinear chroma instead of returning `(0,0)`. The constant-chroma test is the regression.

## Keep the base chroma for classic

Classic keeps `baseChroma`; the luma-only path is implemented. The earlier green-indicator finding
was an off-path `chromaBicubic` artifact, not classic damage.

## Compose deband only after the bilateral

Classic calls `debandRGB(center: classicRGB, applyGrain: false)` only when `strength > 0`; the
legacy/offline mode is the only caller with grain enabled. The deband contributes 0.6–0.7 ms on
scene1/3 and preserves top-1%/5% text gradients. Do not re-add grain or run the deband at strength 0.

## Gate text with the probe

Check strong-edge (top 1%/5% GT mask) text gradient >= off, full PSNR/SSIM >= off, 0 ULP, and
<1.5 ms; re-run all four Gate 0 scenes. GT is sharper than off on strong edges, so "classic >= GT"
is not a denoiser gate; Option A uses `>= off`.

## Keep clamped CAS as a separate probe pass

`clampedCasFrag` consumes the `clearfrag` `rgba16Float` output; never recompute Classic inside it.
Use `sqrt` luma for perceptual contrast weights, add one shared RGB delta to preserve chroma, and
clamp every channel to the local 3x3 min/max. Strength 0 must remain exact identity. The early-stop
gate records a GO gap, not a STOP: CAS improves gradients but stays visibly softer than clean GT.

## Expose CAS as a level, not a hidden strength

Use `ClampedCasLevel` for UI and persistence; raw strength is internal. The settings row is always
visible, but the pass stays conditional on Native + effective Classic + SDR. `C` must restore the
last non-zero level, with Medium fallback, and persist the new level. Keep README and the settings
note in sync.

## Keep dataset scale and baseline fixed

Phase B data stores limited-range BT.709 420v Y `[16, 235]` and normalizes it with `(code - 16) / 219`.
Composite overlays in full-range RGB and convert once at the end. A second
`in_range=full:out_range=tv` pass lifted black to `34` and clipped HUD white to `218`; the fixed
chain reaches white `235`. PSNR is `20*log10(219/rmse)` in `metrics.psnr_db`; use
`audit_dataset.py` for band medians and never quote ad-hoc PSNR values.
Gate 0 packet bytes configure degradation bands only; never feed BPP to the model. The fixed bar is
HEVC top1% `0.6081` and second pass `0.188–0.257 ms`. Text-stroke invention is a hard reject.

# Font mosaic root cause — dynamic viewport scaling

Date: 2026-12-05 · Status: root cause identified · No code changed in this investigation.

## Observed

User: HUD/font mosaic is much worse than chiaki-ng after switching to the dynamic viewport pass.

## Current implementation fact

`Sources/RenderShaders/ClampedCasShaderSource.swift:75-94`:

- final pass creates `constexpr sampler s(filter::linear, ...)`;
- `clampedCasSharpen()` reads the source with nearest integer texel coordinates and applies a 3×3 clamp/sharpen;
- there is no EASU, EWA Lanczos, or edge-directed reconstruction in the final pass.

Therefore the current upscaler is **bilinear sampling plus a 3×3 sharpen**, not a quality upscaler. At 1920×1080 → 4112×2580 (2.14× per dimension), thin glyph edges are expected to look blocky/mosaic.

## chiaki-ng reference

Official source `gui/res/shaders/FSR.glsl` is AMD FSR 1.0.2 ported to mpv. Its metadata shows two passes:

- `//!DESC FidelityFX Super Resolution v1.0.2 (EASU)`
- a later RCAS pass, matching AMD FSR 1.

Official source `gui/src/settings.cpp:1235` sets `placebo_upscaler_default = PlaceboUpscaler::EwaLanczosSharp`; `gui/include/settings.h:85-97` lists `EwaLanczosSharp` and `FSR`. `gui/src/qmlmainwindow.cpp:5328` loads `FSR.glsl`, and `7537-7561` selects it when configured. So chiaki-ng's default is EWA LanczosSharp; FSR is an explicit option/fallback.

## Official AMD basis

AMD GPUOpen, https://gpuopen.com/fidelityfx-superresolution/:

- “FSR is composed of two main passes”
- EASU “performs edge reconstruction”
- RCAS “extracts pixel detail in the upscaled image”
- the page explicitly compares bilinear upscaling with FSR.

AMD CAS header (https://raw.githubusercontent.com/GPUOpen-Effects/FidelityFX-CAS/master/ffx-cas/ffx_cas.h) says CAS is a spatial-only filter; it does not reconstruct edges like EASU.

## Root cause

I optimized for a one-pass, low-bandwidth path and treated Clamped CAS as if it could replace the upscaler. That was the wrong quality tradeoff:

- source-resolution prep was correct;
- exact drawable size was correct;
- **bilinear + 3×3 CAS is not equivalent to chiaki-ng's EWA LanczosSharp or FSR EASU+RCAS**;
- no offline or real-console visual A/B was done before replacing the old EWA path.

The user's complaint is consistent with the code and the official sources.

## Minimal correction proposal

1. Restore a real edge-preserving upscaler in the final pass. First candidate: adapt the existing `ewaLanczos()` shader from `Sources/RenderShaders/ClearShaderSource.swift` to write directly to the drawable, because it is already in this repository and matches chiaki-ng's default EWA Lanczos family.
2. Keep Clamped CAS as a post-upscale sharpener with the source-texel clamp rule, or bypass it during the first A/B so quality differences are attributable.
3. Compare the same 1080p source frame at 4112×2580 against chiaki-ng's EWA LanczosSharp/FSR output before claiming parity.
4. Re-run the stricter performance gate: GPU p95 <= 3.0 ms, FI delta < 1.0 ms, present gap 8.3/8.3/8.3 ms. If EWA is too expensive, evaluate FSR EASU+RCAS or a quality/cost switch with measured evidence.

No code change was made in this investigation.

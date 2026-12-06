# FSR source gate — 2026-12-05

Status: EWA live gate blocked; FSR source constraints verified; implementation paused for decision.

## EWA live gate

Explicit display command was rerun:

```bash
build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 --screen builtin
```

Geometry reached `4112x2580`, but the console returned `Remote Play on Console is already in use` through all 5 retries. No stream, so GPU p95 / FI delta / present gap / visual A/B are not measured.

Log: `.omp/report/renderer-latency/dynamic-viewport-scaling/ewa-live-gate2.log`.

## AMD FSR 1 official source

Sources:

- https://gpuopen.com/fidelityfx-superresolution/
- https://raw.githubusercontent.com/GPUOpen-Effects/FidelityFX-FSR/master/ffx-fsr/ffx_fsr1.h
- https://raw.githubusercontent.com/GPUOpen-Effects/FidelityFX-FSR/master/docs/FidelityFX-FSR-Overview-Integration.pdf

Verified facts:

- FSR 1 is two spatial passes: EASU then RCAS.
- EASU is edge-adaptive anisotropic spatial upsampling; RCAS is a non-scaling sharpening pass applied after EASU.
- Official support is **any area scale factor between 1x and 4x**; table's Performance mode is 2x per dimension / 4x area.
- Inputs must be display-referred perceptual RGB in `[0,1]` (sRGB/Gamma 2.0 style), not linear and not PQ/HLG.
- chiaki-ng's FSR applies to the luma plane only; chroma stays on the normal plane path.

## chiaki-ng source

Sources:

- https://github.com/chiaki-ng/chiaki-ng/blob/main/gui/res/shaders/FSR.glsl
- https://github.com/chiaki-ng/chiaki-ng/blob/main/gui/src/qmlmainwindow.cpp
- https://github.com/chiaki-ng/chiaki-ng/blob/main/gui/src/settings.cpp

Verified facts:

- `FSR.glsl` has EASU + RCAS two passes on `LUMA`.
- FSR is not default; first-run upscaler is `ewa_lanczos`, code fallback is `EwaLanczosSharp`.
- `select_spatial_hook` injects FSR by preset + upscale factor.
- mpv/libplacebo directives and GL-specific gather/bitcast code cannot be copied verbatim into MSL; the algorithm and constants can be ported.

## Chroma evidence

Sources:

- https://johanneskopf.de/publications/jbu/paper/FinalPaper_0185.pdf
- https://libplacebo.org/custom-shaders/
- https://github.com/Artoriuz/glsl-joint-bilateral/blob/main/FastBilateral.glsl
- https://aomediacodec.github.io/av1-spec/av1-spec.pdf

Verified facts:

- Joint bilateral / luma-guided chroma upsampling is a published, mature idea.
- AV1 CfL confirms luma-guided chroma prediction is standardized in encoding.
- libplacebo supports `LUMA`/`CHROMA` hooks and `OFFSET ALIGN`.
- No primary source supports the proposed `<0.1 ms` figure; it must be measured.
- chiaki-ng does not enable a custom luma-guided chroma hook in the checked source.

## Hard conflict

Target `1920x1080 -> 4112x2580` is:

- width scale 2.142
- height scale 2.389
- area scale about 5.12x

This exceeds AMD FSR 1's official 4x area / 2x-per-dimension range. Porting EASU directly to the final size would be outside documented support.

No implementation decision was made in this report.

# Native vs chiaki-ng A/B Plan

Date: 2026-12-02 · Status: active · Branch: `develop`

## Decision

Super-resolution work is frozen. Do not touch the SR probe, SR runtime path, or the
`true-super-resolution` plan until Native SDR matches chiaki-ng closely enough for a valid
comparison.

## Current baselines

- Our build 75 has the uncommitted Native SDR transfer fix: `copyfragSDR` applies the same
  `sdrTransferLut` as the 4K path. This is not yet visually accepted.
- Installed chiaki-ng is 1.10.1 (`/Applications/chiaki-ng.app`, bundle `org.streetpea.chiaking`).
- Chiaki config: `settings.resolution_local_ps5=1080p`, `settings.display_target_trc=0`
  (Auto), `settings.placebo_preset=high_quality_spatial`.
- Chiaki's default upscaler is `EwaLanczosSharp`, not "native"; a fullscreen 4K window therefore
  upscales 1080p and is not an apples-to-apples Native comparison.

## Fixed A/B conditions

- SDR only; HDR off in both.
- PS5 local resolution 1080p; no 720p fallback.
- Frame generation off in both; static scene, no camera motion for the color test.
- Same display, same window size, same fullscreen/SDR color profile.
- Our app: `Native`, cleanup off, sharpness irrelevant.
- Chiaki: upscaler `None` if available, otherwise a 1920×1080 window; FSRCNNX and FSR off;
  deband off; target transfer Auto or BT.1886.
- Capture each window at 1:1 pixels, not a scaled desktop screenshot.
- Use a scene with black shadows, neutral gray, skin/white and saturated color; record app
  build, chiaki version, renderer, transfer, upscaler, window size.

## Order

1. User verifies build 75 Native SDR shadow detail against Clear 4K.
2. If Native is still darker than 4K, fix transfer before comparing chiaki.
3. Run the fixed-condition A/B above.
4. If Native matches chiaki, commit the Native transfer fix separately.
5. Only then decide whether any upscaler/SR work is worth doing.

## No-go

- No SR work.
- No upscaler changes while Native is still wrong.
- No commit or push of the color fix until the A/B result is known.

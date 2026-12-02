# HDR drawable-scale fix and fixed metadata evidence

Date: 2026-12-01 · Status: uncommitted · Goal: eliminate the 2× HDR drawable regression and reduce investigation variables.

## Changes

- `Sources/PS5Stream/Renderer.swift`
  - `cacheGeometry()` now always forces `metalLayer.contentsScale = window.backingScaleFactor` and `metalLayer.drawableSize = bounds * scale`.
  - Caches bounds, backing scale, layer contents scale, layer drawable size for background fit logging.
  - `configureEDR(_:)` calls `cacheGeometry()` immediately after changing pixel format / EDR mode / colorspace and logs the resulting geometry.
  - `render: fit ...` now prints cached bounds, backing scale, contents scale, and layer drawable size.
  - HDR10 metadata restored to fixed `minLuminance: 0.005`, `maxLuminance: 1000`, `opticalOutputScale: 100`.
  - Removed dynamic metadata state and `updateEDRMetadata`.
- `Sources/FramePlanning/HDRColor.swift`
  - Removed `effectiveMaxLuminance`.
- `Tests/FramePlanningTests/HDRPipelineTests.swift`
  - Removed dynamic-max-luminance boundary tests.
- `Sources/PS5Stream/HEVCDecoder.swift`
  - Added lower-right `R★` region sampling (`x=0.72..0.82`, `y=0.60..0.75`) with raw 10-bit Y min/max and PQ/nits conversion.

## Geometry evidence

After the fix, fullscreen built-in XDR A/B at the same geometry:

- HDR:
  - `render: configureEDR on=1 bounds=2056x1290 backing=2.00 contentsScale=2.0 drawable=4112x2580`
  - `render: HDR EDR on (extendedLinearITUR_2020, HDR10 metadata min=0.005 max=1000 opticalOutputScale=100)`
  - `render: fit hdr=1 exactCopy=0 sharpness=0.45 in=3840x2160 drawable=4112x2580 mode=clear format=115 bounds=2056x1290 backing=2.00 contents=2.0 layerDrawable=4112x2580`
- SDR from the same post-fix build before the final log-only edit:
  - `render: fit hdr=0 exactCopy=0 sharpness=0.45 in=3840x2160 drawable=4112x2580 mode=clear format=80 bounds=2056x1290 backing=2.00 contents=2.0 layerDrawable=4112x2580`

The previous HDR `1512x850` / SDR `3024x1700` mismatch is no longer present at the same fullscreen geometry.

A later SDR retry hit `stream: ended (Unknown Session Request Error)` before `fitfrag`, so it is not used as evidence. No process was left running.

## R★ region evidence

The captured page was not guaranteed to be the brightness-calibration page. The new region sampler produced:

- `decoder: raw x420 starRegion x=1382..1574 y=648..810 Y=25984/0x6580..36992/0x9080`
- `decoder: raw x420 star PQ=0.3904..0.5868 nits=29.192..215.119`

These values correspond to whatever page was active, not the requested `R★` page. The user must set the exact brightness-calibration page with slider 15 to obtain meaningful `R★` numbers.

## Verification

- `swift test`: passed.
- `Tools/make-app.sh`: built `build/PS5Stream.app` version 0.0.0 build 56.
- `git diff --check`: clean.
- No `PS5Stream` process left running.
- No commit.

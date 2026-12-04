# Native presentation path audit

Date: 2026-12-04 · Status: evidence complete · No code change

## Question

Does Native mode apply a second ordinary bilinear stretch when a 1920x1080 restored texture is
shown in a HiDPI window? This audit separates the app's Metal passes from Core Animation scaling.

## Evidence

- `Sources/FramePlanning/OutputResolution.swift:8-13`: `.native.size` is `(1920, 1080)`.
- `Sources/PS5Stream/Renderer.swift:953-965`: `cacheGeometry()` sets `metalLayer.contentsScale` to
  the window backing scale, but for Native sets `metalLayer.drawableSize` to the fixed
  `outputResolution.size`, not `bounds * backingScale`.
- `Sources/PS5Stream/Renderer.swift:957` and `:349`: Native uses `contentsGravity = .resizeAspect`.
- `Sources/PS5Stream/Renderer.swift:1502-1541`: the pre-render chain writes the decoded/restored
  result into a 1920x1080 ready texture. Native uses the nearest-copy path; no Metal resample is
  performed here.
- `Sources/PS5Stream/Renderer.swift:1597-1641`: `presentReady` requires the drawable and ready
  texture to be equal in Native; the observed build logs `exactCopy=1`, selecting `copyPipeline`
  with `filter::nearest` (`Sources/RenderShaders/RenderShaderSource.swift:117-121`). No app-side
  bilinear or RCAS fit pass runs at final present in Native.
- Real log from the tested build: `render: fit hdr=0 exactCopy=1 sharpness=0.00 in=1920x1080
  drawable=1920x1080 resolution=native format=80 bounds=2056x1290 backing=2.00 contents=2.0
  layerDrawable=1920x1080`. The layer's backing area is therefore about `4112x2580` pixels while
  its drawable remains `1920x1080`.
- Apple's `Managing your game window for Metal in macOS` documents that a drawable size need not
  match the screen and that a mismatched drawable scales when presented; for direct-to-display it
  describes high-quality hardware up/downscaling. The exact windowed filter is not specified.

## Finding

There is **no extra bilinear pass in the app's Metal pipeline**: decode, restoration, CAS, ready
texture, and final drawable are all 1920x1080 with nearest copy. There **is** a real system
compositor scale from the fixed 1920x1080 drawable to the HiDPI layer's physical pixel area. That
scale is outside the shader and cannot be controlled by the current `fitfrag` sharpness setting
because `exactCopy=1` bypasses `fitfrag`.

This is a plausible residual softness source, but “ordinary bilinear” is not proven; the evidence
only establishes a compositor scale and its size mismatch.

Source comment drift: `Sources/PS5Stream/Renderer.swift:1-3` still says the layer never rescales a
finished frame and the window server adds no second blur. The current fixed-drawable Native path
does not support that statement. No source comment was changed in this read-only audit.


## Disposition

Do not change this under the already-closed 1x CNN/Makefile-style quality scope. A real fix would
be a separate architecture experiment: make the final drawable follow `view.convertToBacking(bounds)`
in Native, keep the 1920x1080 restoration source target, and use one controlled final resample in
the app. That needs new tests, latency/GPU A/B, and explicit approval before implementation.

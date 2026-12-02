# HDR Pipeline · Scenarios

## Green or wrong-color edge

Check transfer attachment and proxy conversion order. Do not fix by relabeling metadata unless current source proves the
pixel values already match.

## Static font flicker

Check whether near-static frames alternate between 8-bit PQ proxy and native 10-bit output. Apply or verify static
bypass with hysteresis.

## Motion tearing with frame generation

Check for raw-frame blending. If present, replace with the current source-correct proxy path or disable interpolation
for that case.

## SDR regression

Confirm SDR uses its fast path and is not forced through HDR proxy conversion.

## Screenshot comparison

Record build, crop, scaling, display, and capture path. Regenerate locally instead of committing large screenshots.

## External API claim

If a claim depends on Apple MetalFX or VideoToolbox behavior, cite official documentation or source and keep confidence
explicit.

# Restoration · Practices

## Keep the uniform layouts in sync

`ClearUniforms` is declared in the MSL string, `Renderer.swift`, and `EnhancementProbe/main.swift`.
Update all three on any field change; `ShaderCompileTests` compiles the MSL side but cannot catch a
Swift/MSL mismatch.

## Test entry points, not helpers

`ShaderCompileTests` asserts `clearfrag` is in `functionNames` and `restorationLuma` is not. Do not
call `makeFunction` on helpers; Metal does not expose them as entry points.

## Measure before activation

Task 4 owns the offline fixture and the GPU/LSB numbers; Task 5 owns the renderer wiring and the
one-way budget lock. Keep the `cleanup` bridge until both land.

## Verify the chroma geometry

One chroma texel is two luma texels in 4:2:0. Sampling luma per luma texel while sampling chroma
per chroma texel misaligns edge protection by 2x.

## Keep the SDR path honest

Do not route HDR through restoration to simplify the pipeline. HDR returns after the base
YCbCr→RGB conversion.

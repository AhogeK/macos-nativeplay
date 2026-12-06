# Addendum: FSR1 direct contentRect path — 2026-12-05 · Status: completed

## Decision

Replace the current bilinear + Clamped CAS final pass with the existing EWA Lanczos core for source-to-drawable upscaling. First round bypasses Clamped CAS completely (`CAS strength = 0`) to isolate font-edge quality.

## Hard boundaries

- `ewaLanczos()` uses `uv * src.get_width/height`, integer texel centers, no `dfdx/dfdy`, no hardcoded 1920×1080. Dynamic `uvScale/uvOffset` from `ViewportScaling` must be applied before kernel sampling.
- The ready texture is linear source-domain RGB; EWA 2×2 clamp stays in that domain, then SDR transfer/dither or HDR headroom mapping is applied.
- Fit letterbox areas must be cleared by `loadAction.clear` and excluded by viewport/scissor.
- When `contentRect` is smaller than the source in either dimension, use hardware bilinear one-tap fallback; do not run the 13-tap EWA kernel.
- No same-pass CAS after EWA. That would be 5×13 samples and is explicitly out of scope.
- Only after EWA quality/performance A/B may a separate RCAS/EASU two-pass path be considered.

## Files

- `Sources/FramePlanning/ViewportScaling.swift` — add `usesEwaUpscaling`.
- `Sources/RenderShaders/ClearShaderSource.swift` — expose EWA sampling helper and final EWA fragment.
- `Sources/PS5Stream/Renderer.swift` — EWA pipeline + LUT, final pass selection, CAS bypass.
- Tests — shader entry and fallback assertions.
- `.omp/report/renderer-latency/dynamic-viewport-scaling/` — A/B result.

## Acceptance

- Static: build, full tests, package, boundary, diff check PASS.
- Visual: HUD/menu font edges no longer show source-grid mosaic and compare favorably to chiaki-ng under the same source frame.
- Performance: GPU p95 <= 3.0 ms, FI delta < 1.0 ms, present gap 8.3/8.3/8.3 ms, no resize jank.
Outcome: EWA final pass implemented with CAS bypass; static build/test/package/boundary PASS; two review rounds fixed. Live A/B blocked by PS5 Remote Play already in use at 4112x2580.
FSR1 EASU+RCAS direct path implemented with official-source constants and perceptual RGB; two review rounds fixed. Static PASS; live A/B blocked by PS5 already in use. Direct scale exceeds official FSR1 area range and remains an explicit experiment.
Final outcome: FSR1 EASU+RCAS became the SDR upscale path; RCAS SDR dither was restored. The user reported no banding in an active scene; the performance gate remains partial for FI delta.

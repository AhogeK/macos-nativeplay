# Plan: Stage 0 EnhancementProbe Date: 2026-11-30 · Status: completed

Outcome: probe built and run on all captures. SDR Catmull 1.16 ms @4K; RCAS 0.47 ms with visible contrast/edge gain; FSRCNNX Fast 6.10 ms, HQ 15.5 ms (earlier HQ number was a preset bug); source 1080p HDR peak is 312 nits, so Catmull 344, RCAS 455, CNN 371 all fail the ±2% gate. EASU+RCAS reached 0.88 ms @1440p and 1.90 ms @4K (median), with HDR 306.3 nits vs source 312; dynamic 120-frame gate still open, so no Renderer integration. Reports: `enhancement-probe-stage0.md`, `enhancement-probe-cnn-first.md`, `enhancement-probe-source-peak-rcas.md`, `enhancement-probe-easu-rcas.md`.

## Objective
Compare the existing Catmull-Rom path against `MTLFXSpatialScaler` on the recorded native PS5 SDR/HDR streams. Produce per-frame timings, PNG previews and machine-readable metrics before touching `Renderer` or adding ML models.

## Inputs
- `~/Movies/PS5Enhancement/sdr`: 120 × 1920×1080, 8-bit 420v, Rec.709.
- `~/Movies/PS5Enhancement/hdr10`: 120 × 1920×1080, 10-bit x420, Rec.2020 + PQ.
- `~/Movies/PS5Enhancement/motion`: 120 × 1920×1080, 8-bit 420v, for ghost checks later.

## Affected Files
- `Package.swift`: add `RenderShaders` target and `EnhancementProbe` executable.
- `Sources/RenderShaders/RenderShaderSource.swift`: move the existing Metal shader string here.
- `Sources/PS5Stream/Renderer.swift`: import the shared shader instead of embedding it.
- `Sources/EnhancementProbe/main.swift`: raw YUV reader, Metal pipelines, spatial arm, PNG and JSON output.

## Implementation Steps
1. Extract the shader source and confirm the app still builds.
2. Add the probe target: read `meta.json`, load Y/C planes, create `.r8/.rg8` or `.r16/.rg16` textures.
3. Encode YUV → rgba16F, then both arms: Catmull-Rom and `MTLFXSpatialScaler`.
4. Render one output PNG per arm and a `metrics.json`; first run 12 frames with stride 10.
5. Run SDR, HDR and motion samples; inspect crops and timing before selecting the next arm.

## Verification
- `swift build` and `swift test --filter FramePlanningTests`.
- Probe output has the requested frame count; PNGs are non-black; HDR preview is tone-mapped from PQ.
- No changes to the live `Renderer` path beyond the shared string extraction.

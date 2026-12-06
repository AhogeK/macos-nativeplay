# FSR banding fix — verification report

Date: 2026-12-06 · Branch: develop · Status: visual PASS, performance PARTIAL · No commit/push at writing time.

## Fix under review

- `Sources/RenderShaders/FsrShaderSource.swift:238` adds the same SDR dither as
  `Sources/RenderShaders/ClearShaderSource.swift:336`:
  `finalDither(in.pos.xy) * (0.5 / 255.0)` before 8-bit output.
- `Sources/PS5Stream/Renderer.swift:404` keeps the EASU target `.rgba16Float`;
  `Renderer.swift:1968-1974` allocates the intermediate as FP16.
- `Renderer.swift:409` binds RCAS to `.bgra8Unorm`, so the dither is applied at the real
  quantization boundary.
- `Renderer.swift:1601-1602` enters FSR only for SDR upscale; HDR and downscale stay on the
  existing EWA/bilinear paths. RCAS sharpness is 0 at `Renderer.swift:1675`.
- `Tests/FramePlanningTests/ShaderCompileTests.swift:219-276` feeds a constant 0.5 FP16 input
  through the real `.bgra8Unorm` RCAS pipeline and asserts more than one red byte, so removing
  the dither makes the test fail.
- `README.md:16,36,49` now describe SDR FSR, HDR EWA, and bilinear downscale accurately.

## Static verification

- Two independent reviewers found no blockers (logic confidence 0.9, style confidence 0.86).
  Three P3 README findings were fixed.
- `swift test --filter ShaderCompileTests`: 6/6 passed after a verified red→green dither test.
- `swift test`: passed.
- `Tools/make-app.sh`: build 101 packaged.
- `.omp/tools/check-ai-boundary.sh`: PASS.
- `git diff --check`: PASS.

## Live gate

Command:

```bash
build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 --screen builtin
```

Raw log: `.omp/report/renderer-latency/dynamic-viewport-scaling/fsr-banding-live.log`.

Observed:

- Exact geometry `4112x2580` reached; `render: fit hdr=0 fsr=1 ewa=0 cas=0.00`, mode `fit`.
- HUD `GPU` samples: mean 2.032 ms, p95 nearest-rank 2.89 ms, max 2.92 ms.
  Gate `GPU p95 <= 3.0 ms`: **PASS** for the HUD metric.
- `present gap p10/p50/p95` is `8.3/8.3/8.3 ms` on every active HUD sample.
  Gate: **PASS**. No 0 fps or decode stall during the stream.
- `fi` versus the 1080p-window static control:
  p50 `16.3` vs `14.7` ms (`+1.6`); p95 `46.9` vs `23.7` ms (`+23.2`).
  Strict `< 1.0 ms` gate: **FAIL / not isolatable**.
- The p95 is dominated by one `fi: interpolated 46.86 ms` startup sample. After connection the
  stream was nearly static (`RX 0.3 Mbit/s`), so this run cannot separate FSR cost from startup
  warm-up and scene cadence.
- Stage0 per-frame `gpu p95` ranges `8.0-9.6 ms`. This is a different metric from HUD `GPU`;
  if the intended gate is raw per-frame GPU, the run does **not** pass.

## Verdict

The banding fix is code-correct, static gates are green, and the user reported no banding in the active scene. HUD GPU and present cadence pass; FI delta remains blocked by a startup spike and a near-static scene, so the full performance gate is not claimed.

## Next gate

1. Keep the console awake and in an active menu/gameplay scene for at least 30 s.
2. Capture the same HUD log plus a screenshot of the dark gradient / HUD text area.
3. Recompute FI delta excluding the first 3 s and the startup interpolation.
4. Close only if HUD GPU p95 `<= 3.0 ms`, FI delta `< 1.0 ms`, and present gap stays
   `8.3/8.3/8.3 ms`. If raw stage0 GPU p95 is the intended gate, decide separately before closing.

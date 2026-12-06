# EWA final-pass A/B — implementation report

Date: 2026-12-05 · Status: static PASS, live A/B BLOCKED · No commit/push.

## Implemented

- `ViewportScaling.usesEwaUpscaling` is true only when the content rectangle is not smaller than the source in either dimension.
- `ewaLanczos()` was refactored into `ewaLanczosSample(src, uv, lut)` using `uv * src.get_width/height`, integer texel centers, 13 taps, and a 2×2 clamp. No `dfdx/dfdy`, no fixed 1920×1080.
- `finalEwaFrag` applies the dynamic `uvScale/uvOffset`, EWA sample, then HDR headroom mapping or SDR transfer + dither.
- Fit letterboxing still uses `loadAction.clear` plus viewport/scissor restricted to `contentRect`.
- Downscaled windows use `finalPresentFrag`; CAS strength is zero there, so it samples with hardware bilinear through the sampler instead of nearest `src.read`.
- First A/B round bypasses Clamped CAS everywhere. HUD/log report `cas=0.00`; no `classic+cas` label is emitted.
- JINC LUT restored and bound only on the EWA path.

## Review fixes

Two independent reviewers found and I fixed:

- fallback path was nearest despite the linear claim; added a Metal output test and switched to `src.sample(s, uv)` when CAS strength is zero;
- CAS was bypassed in the present path but still reported active in telemetry; pre-render now emits `casActive: false` and removes dead CAS frame fields.

## Static verification

- `swift test`: all XCTest and Swift Testing cases passed, including:
  - `ShaderCompileTests` (`finalEwaFrag`, bilinear fallback output test)
  - `ViewportScalingTests` (EWA upscale / downscale fallback)
- `Tools/make-app.sh`: build 101 packaged.
- `.omp/tools/check-ai-boundary.sh`: PASS.
- `git diff --check`: PASS.

## Live attempt

Command used explicit display selection:

```bash
build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 --screen builtin
```

Observed:

```text
render: geometry bounds=2056x1290 ... drawable=3024x1636 -> 4112x2580 gravity=resize mode=fit
window: fullScreen true
stream: ended (Remote Play on Console is already in use)
quitting: Remote Play on Console is already in use
```

Full log: `.omp/report/renderer-latency/dynamic-viewport-scaling/ewa-live-gate.log`.

No stream was established, so quality A/B, GPU p95, FI delta, present gap and resize behavior are **not measured**. The gate is blocked, not passed.

## Rerun requirement

Free the PS5 Remote Play session, then rerun the same command and check HUD/menu font edges against chiaki-ng. Hard gate:

1. GPU p95 <= 3.0 ms
2. FI delta < 1.0 ms versus 1080p window
3. present gap 8.3/8.3/8.3 ms with no new drops or resize jank

If EWA exceeds the gate or font edges remain worse than chiaki-ng, the next approved option is AMD FSR 1.0 EASU+RCAS two-pass port.

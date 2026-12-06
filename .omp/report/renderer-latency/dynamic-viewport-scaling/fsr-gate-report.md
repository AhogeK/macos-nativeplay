# FSR1 direct-path implementation report

Date: 2026-12-05 · Status: static PASS, live A/B BLOCKED · No commit/push.

## Implemented from primary sources

Sources used:

- AMD FSR 1: https://gpuopen.com/fidelityfx-superresolution/
- AMD `ffx_fsr1.h`: https://raw.githubusercontent.com/GPUOpen-Effects/FidelityFX-FSR/master/ffx-fsr/ffx_fsr1.h
- chiaki-ng `FSR.glsl`: https://github.com/chiaki-ng/chiaki-ng/blob/main/gui/res/shaders/FSR.glsl

Implemented:

- `FsrShaderSource.swift`: MSL port of FSR1 EASU + RCAS.
  - EASU: official constants, 12-tap directional/anisotropic Lanczos approximation, luma-only edge analysis, full RGB output, perceptual-domain input, 2×2 local clamp.
  - RCAS: separate non-scaling 3×3 adaptive sharpening pass.
  - No mpv directives, no GLSL bitcast hacks, no `dfdx/dfdy`.
- `FsrConstants.swift`: official `FsrEasuConOffset` and `FsrRcasCon` transforms.
- Renderer:
  - SDR upscale: EASU → full-size perceptual intermediate → RCAS → drawable, both passes limited to exact `contentRect`.
  - HDR: EWA Lanczos fallback.
  - `scale < 1`: hardware linear fallback.
  - Fit letterbox: clear + viewport + scissor; RCAS taps clamped to `contentRect`.
  - Zoom crop: classification based on cropped effective source region, not full source size.
- `ClampedCasState.note`, settings row and README now state FSR1 RCAS is the active SDR upscale sharpener; Clamped CAS level is stored only.
- Chroma-guided upsampling deferred, per user decision.

## Risk explicitly accepted

AMD FSR 1 documented range is 1x–4x area scale (2x per dimension). The requested target 1920×1080 → 4112×2580 is about 5.12x area and 2.39x vertical. This direct path is an explicit experimental route chosen by the user, not an official-range configuration. It must be judged by the measured gate.

## Independent review fixes

Two reviewers found and I fixed:

- Zoom crop was misclassified as downscale; now uses effective source viewport.
- RCAS sampled black letterbox neighbors at `contentRect` edges; taps now clamp to the content rect.
- `viewportMode` was read unlocked in pre-render; telemetry and ReadyFrame now use `scaling.mode`.
- Settings/README qualified "FSR1 RCAS active" to SDR upscale only.

## Static verification

PASS:

- `swift test` (including `FsrConstantsTests`, `ShaderCompileTests`, `ViewportScalingTests`)
- `Tools/make-app.sh` build 101
- `.omp/tools/check-ai-boundary.sh`
- `git diff --check`

## Live gate

Command with explicit display:

```bash
build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 --screen builtin
```

Geometry reached `4112x2580`, but PS5 returned `Remote Play on Console is already in use` on all retries. No stream, so no quality A/B, GPU p95, FI delta, present gap or resize result.

Log: `.omp/report/renderer-latency/dynamic-viewport-scaling/fsr-live-gate.log`.

Gate remains blocked, not passed.

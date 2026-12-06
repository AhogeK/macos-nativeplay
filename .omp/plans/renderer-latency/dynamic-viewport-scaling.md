# Plan: Dynamic viewport scaling with source-resolution preparation — 2026-12-05 · Status: completed

## Objective

Remove fixed `OutputResolution` tiers and render the decoded 1080p stream directly to the exact physical pixels of the window/drawable. Keep source-domain Classic + Clamped CAS at the source texel grid; perform Fit/Zoom/Stretch mapping, CAS sampling with source texel size, and final dither in one present pass. Default to real physical pixels with no arbitrary cap.

## Verified facts

- `Renderer.swift:1487-1495`: `presentTexture` and `casTexture` are already `srcW×srcH` (1920×1080 for the stream).
- `Renderer.swift:533-550`: `readyPool` currently uses `OutputResolution.size`; default is 3840×2160 and is the only large intermediate ring.
- `Renderer.swift:1502-1546`: decode/Classic and optional Clamped CAS run on source-size textures.
- `Renderer.swift:985-997`: native drawable is fixed 1920×1080; non-native uses `bounds × backingScaleFactor` with rounding.
- `ClampedCasPolicy.swift:70-75`: CAS is gated on Native + Classic + SDR + non-off level.
- `RenderShaderSource.swift:139-159`: current final RCAS uses input texture texels; it is not the Clamped CAS shader and must not be conflated with it.

## Affected files

- `Sources/FramePlanning/ViewportScaling.swift` — new pure value type: Fit/Zoom/Stretch, exact drawable size, UV transform, content rect, downscale CAS guard.
- `Sources/FramePlanning/SettingsMigration.swift` — remove `outputResolution` migration; add `viewportMode`; silently ignore legacy resolution keys without touching other settings.
- `Sources/FramePlanning/OutputResolution.swift` — delete fixed tier enum and defaults.
- `Sources/FramePlanning/ClampedCasPolicy.swift` — remove resolution-tier gate; accept source/destination scale and effective mode.
- `Sources/FramePlanning/RestorationModeLine.swift` — HUD/telemetry text uses real source and output with mode label.
- `Sources/RenderShaders/ClampedCasShaderSource.swift` — add final present fragment that samples source texels through a 3×3 Clamped CAS kernel and applies dither.
- `Sources/RenderShaders/RenderShaderSource.swift` — leave legacy shaders intact unless a compile collision forces removal; add no second CAS implementation.
- `Sources/PS5Stream/Renderer.swift` — source-size `readyPool`, exact `drawableSize`, `.resize` gravity, viewport/scissor, final pass wiring, remove RCAS sharpness use.
- `Sources/PS5Stream/SettingsPanel.swift` — replace Resolution popup with Fit/Zoom/Stretch; remove RCAS sharpness row; keep CAS popup.
- `Sources/PS5Stream/main.swift` — update top comment only if it claims fixed native drawable.
- `README.md` — keep settings and behavior truthful.
- Tests — replace `OutputResolutionTests.swift`, update `SettingsMigrationTests.swift`, `RestorationModeLineTests.swift`, `ShaderCompileTests.swift` as needed.

## Implementation steps

1. RED: add `ViewportScalingTests` for Fit letterbox, Zoom crop, Stretch full, odd physical size preservation, max texture clamp, and downscale CAS attenuation. Keep existing tests untouched until the new API fails.
2. GREEN: implement `ViewportScaling` with exact `convertToBacking` size (`max(1, min(rounded, maxTextureDimension))`), no even alignment; `scale < 1` attenuates CAS strength to zero.
3. Replace settings type: `viewportMode` migration/default `.fit`, delete `OutputResolution`, update settings panel and migration tests. Never modify lowLatency/frameGeneration/CAS keys.
4. Renderer wiring: `readyPool.ensure(srcW, srcH)`, source-resolution scale/copy pass unchanged in size, final present pass renders to drawable with mode-derived viewport/scissor, Clamped CAS source texel step, and dither. Do not rebuild ready slots on window resize.
5. HUD/README: report `1920x1080 -> 4112x2580 [fit]`, remove fixed tier labels.
6. Full tests, package, then real-device Step 4.

## Three hard corrections

- No intermediate texture may follow `drawableSize`; `presentTexture`, `casTexture`, and `readyPool` stay at source resolution.
- `drawableSize` must be exact rounded backing pixels; no even truncation. Even alignment belongs only to 4:2:0 buffers.
- Gate is stricter than one frame: GPU p95 <= 3.0 ms, FI delta < 1.0 ms vs 1080p, present gap 8.3/8.3/8.3 ms with no new drops or resize jank.

## Dependencies

- No new SwiftPM packages.
- Real-console validation needs PS5 at the configured host and explicit `--screen builtin` for comparability.

## Risks and non-goals

- Risk: moving Clamped CAS into the present pass changes source texel addressing; verify with the existing CAS tests plus a new final-shader compile test.
- Risk: HDR present pipeline uses `.rgba16Float`; keep HDR gate out of CAS and retain headroom mapping.
- Non-goal: MetalFX integration, new cap switch, temporal filtering, queue/renderer lock rewrites, commit/push.

## Success criteria

- `swift test --filter ViewportScalingTests` green after RED→GREEN; `swift test` green; `Tools/make-app.sh` green.
- `git diff --stat -- Sources Tests` contains only intended public files; AI artifacts separate.
Outcome: dynamic scaling and real upscalers shipped; EWA and FSR1 paths implemented, user confirmed no banding; full-screen HUD GPU and present gates pass, FI delta remains unisolated.

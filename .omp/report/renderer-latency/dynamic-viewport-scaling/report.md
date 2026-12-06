# Dynamic viewport scaling — implementation and verification

Date: 2026-12-05 · Branch: develop · Status: visual PASS, performance PARTIAL · No commit/push at writing time.

## Delivered

- Fixed `OutputResolution` and its 1080p/1440p/4K tiers are removed.
- New `ViewportScaling` computes exact physical drawable size, Fit/Zoom/Stretch rectangles, UV crop transforms, and downscale CAS bypass.
- `SettingsMigration.viewportMode` persists Fit/Zoom/Stretch; legacy resolution keys are ignored and cleaned. lowLatency, frameGeneration and CAS keys are untouched.
- `readyPool` and the source-size textures stay at the decoded source resolution; window resize does not rebuild a large intermediate.
- `Renderer` presents with `.resize` gravity, exact backing pixels, viewport + scissor, source-texel Clamped CAS, and final dither.
- Settings and README now describe Scaling instead of Resolution/RCAS sharpness. HUD shows `source -> drawable [mode]`.

## Review fixes

Two independent reviewers found and I fixed:

- P0: pre-render command buffer was not committed; added `cb.commit()`.
- P1: Restoration target/action and CAS popup items/target were accidentally removed; restored.
- P2: CAS bypass could be stale across a resize; `ReadyFrame` now stores base eligibility/strength and present time applies current `casStrengthScale`.
- P2: cached geometry was published before `drawableSize`; it is now published after the layer update.

## Static verification

- `swift test`: 150 XCTest cases + 17 Swift Testing cases passed.
- `Tools/make-app.sh`: build 101 packaged.
- `.omp/tools/check-ai-boundary.sh`: PASS.
- `git diff --check`: PASS.
- Runtime diff: `README.md` plus `Sources/FramePlanning`, `Sources/PS5Stream`, `Sources/RenderShaders`, and their tests only.
- No `OutputResolution` runtime reference remains; legacy key strings exist only in the migration cleanup list and migration tests.

## Live gate

Command (explicit screen):

```bash
build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 --screen builtin
```

Observed:

```text
render: geometry bounds=2056x1290 backing=2.00 ... drawable=3024x1636 -> 4112x2580 gravity=resize mode=fit
window: fullScreen true frame (0.0, 0.0, 2056.0, 1290.0)
chiaki: Reported Application Reason: 0x80108b10 (Remote is already in use)
stream: ended (Remote Play on Console is already in use)
quitting: Remote Play on Console is already in use
```

The exact 4112×2580 drawable geometry was reached, but no stream was established. GPU p95, FI delta, present gap and resize behavior are therefore **not measured**. The gate is blocked, not passed.

Full log: `.omp/report/renderer-latency/dynamic-viewport-scaling/live-gate.log`.

## Gate to rerun after freeing the console

With Classic + CAS + frame generation 60→120 active at 4112×2580, all three must hold:

1. render `GPU p95 <= 3.0 ms`;
2. `fi` time increase versus the 1080p window `< 1.0 ms`;
3. `present gap p10/p50/p95 = 8.3/8.3/8.3 ms`, with no new drops or resize jank.

No cap is added until these numbers say it is needed.

## FSR banding fix follow-up (2026-12-06)

- RCAS SDR dither restored and verified with a red→green 8-bit output test.
- Static checks passed; two reviews found no blockers and three README findings were fixed.
- Live 4112x2580 run: HUD GPU p95 2.89 ms and present gap 8.3/8.3/8.3 ms pass.
- FI delta versus 1080p window is +1.6 ms p50 / +23.2 ms p95, dominated by a startup 46.86 ms sample.
- User confirmed no banding; release accepted with the FI-delta caveat. A warm active-scene performance rerun remains an optional follow-up, not a ship blocker.
- Full evidence: `.omp/report/renderer-latency/dynamic-viewport-scaling/fsr-banding-fix-report.md`.

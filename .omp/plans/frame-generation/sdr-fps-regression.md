# SDR Frame-Generation 120→90 Regression Plan

Date: 2026-12-02 · Status: rejected — reverted to HEAD · Branch: `develop`

## Objective

Restore a stable 120 output cadence in SDR Clear 4K + Frame generation after the
busy-VT fallback change, without copying a Windows-specific implementation.

## Evidence

- `~/Library/Logs/PS5Stream.log:74`: `in 90 fps, shown 90 fps, skipped 0`,
  `present gap 8.3/25.0 ms`, `queue peak 3`, `no_pend 30`.
- `~/Library/Logs/PS5Stream.log:73`: preceding second is `in 103 fps` with
  `fi: real fallback` and `render: emit gap`.
- `~/Library/Logs/PS5Stream.log:52-65`: the same build initially reports
  `in 120 fps` with no fallback burst; the drop begins with the first sustained
  `fi: real fallback (vt busy)` sequence.
- `~/Library/Logs/PS5Stream.log:50-74`: `dec out 60` stays 60 while renderer
  `in` falls to 90; `skipped` stays 0. Queue drops are not the cause.
- `Sources/PS5Stream/Renderer.swift:281-290`: real-only output count is derived
  from `isFrameGenerationActive` at callback time.
- New FG run at 12:55:34–12:55:46 with the diagnostic binary:
  - every `fi: real-only` line is `active=1 count=2 refresh=120`;
  - steady state is `in 90`, `shown 90`, `skipped 0`, `no_pend 30`;
  - `fi: interpolated` is `22.28–24.20 ms`.
- This disproves the count-1 hypothesis. The interpolator is producing two beats,
  but VT takes longer than one 16.7 ms source interval; the 90 fps plateau is a
  throughput limit plus pair-burst presentation, not a source/queue drop.
- `Sources/FramePlanning/FrameGenerationPlan.swift:58-60`: that count is 2 when
  frame generation is active, otherwise 1.
- `Sources/PS5Stream/Renderer.swift:143-147`: `isFrameGenerationActive` is a
  live predicate over mode and cached display refresh.
- `Sources/PS5Stream/FrameInterpolator.swift:151-165`: a busy VT call emits the
  current real frame and marks the late pair for discard.
- Apple `VTLowLatencyFrameInterpolationConfiguration`: interpolation needs a
  source and previous frame; `VTFrameProcessor.process` is asynchronous.
- Apple `CADisplayLink` / ProMotion guidance: `targetTimestamp` is the display
  deadline; callback rate is not guaranteed and a missed callback loses the
  next refresh.
- Veyra `docs/FG_NO_LATENCY_GROWTH_2026-11-01.md`: never wait for a late
  generated frame; show the real frame, use a faster path or skip generation.
- Veyra `include/veyra/engine/LivePairLatency.h:95-130`: after sustained FG
  rejection, hold real-frame presentation and expire generated frames; resume
  only after several admitted pairs.

## VT throughput probe

- A local `VTFrameProcessor` probe (24 frames, 4 warm-up) measured:
  - 1920×1080: avg 17.49 ms, p50 15.19 ms, max 56.26 ms;
  - 1280×720: avg 6.78 ms, p50 5.67 ms, max 16.16 ms;
  - 960×540: rejected by VideoToolbox (`-19740`).
- The app reports `fi: interpolated 22.28–24.20 ms` at 1080p, above one
  16.67 ms source interval. 720p is the smallest supported level that fits the
  interval with headroom.

## Chosen approach

SDR runs VT at 1280×720: downscale the two 1080p sources with vImage, interpolate,
then upscale the generated 720p picture back to 1080p. Real frames remain native
1080p; HDR keeps the existing 1080p VT path and P010 upshift. This follows
Veyra's rule that a generated frame may be lower quality and must never delay
the real frame.

The remaining risk is visible softness in moving generated frames. It must be
checked on the real display; the 1080p real frame and Clear 4K path stay unchanged.

## Hypothesis

The 90 fps arithmetic is consistent with VT processing roughly 45 pairs/s at
22–24 ms. `count=2` is confirmed, so the count is not the defect. The fix is to
reduce VT work per pair, not to add another fallback or queue.

## Steps

1. Add a rate-limited diagnostic log at `Renderer.onRealOnly` containing
   `generationActive`, `count`, and `cachedMaxFPS`. This must not change output
   behavior.
2. Build and run the exact SDR Clear 4K + Frame generation path; capture one
   stable 120→90 transition.
3. If `count == 1` while the interpolator is active, make the double-beat
   decision derive from the active producer/refresh contract and add a focused
   policy test.
4. If `count == 2`, investigate `enqueue`/presentation ordering and compare
   against Veyra's absolute output grid; do not change the count.
5. Verify with focused tests, full `swift test`, package build, and a real
   SDR 120 Hz smoke run. Record the exact build.

## Scope / no-go

- No HDR changes.
- No mode UI or settings changes.
- No commit or push without current-turn authorization.
- No claim of a fix from logs alone; a user-visible 120 Hz run is required.

## Acceptance

- `in` and `shown` remain approximately 120 during SDR Clear 4K + Frame
  generation with VT fallback active.
- `fi: real fallback` may still appear, but must not produce a 30 ms source
  gap or a sustained 90 fps plateau.
- Focused and full tests pass; package builds.

## Final outcome (2026-12-02)

The 720p experiment was rejected: it still reported `in 90` and produced green flicker. The
uncommitted Unit 1 and 720p code was reverted to HEAD `25d058c`; the restored 1080p baseline
then reported `in 120, shown 120` and the user confirmed the restoration. The VT latency probe
is retained only as rejected evidence, not as a recommended path.

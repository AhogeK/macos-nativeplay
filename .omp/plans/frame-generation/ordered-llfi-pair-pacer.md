# Plan: Ordered LLFI pair pacer for stable 120fps

Date: 2026-12-05 · Status: archived · Branch: `develop`

## Objective

Keep the existing 60→120 LLFI path and CAS, but stop the visible judder caused by late,
out-of-rhythm pair emission. Do not drop to 60fps and do not reintroduce rejected high-buffer VTFRC.

## Evidence

- Live logs 16:23–16:26: `no_pend 0`, `present gap 8.3/8.3/8.3 ms`, but repeated
  `emit gap 30–52 ms`; `fi` is typically `18–23 ms`, p95 intervals reach `25.6 ms`.
- Apple `VTFrameProcessor` documentation says frames are processed one at a time per session.
  URL: https://developer.apple.com/documentation/videotoolbox/vtframeprocessor
- `.omp/report/renderer-latency/high-buffer-llfi-throughput.md`: 2-processor LLFI is unstable
  (`12.68–21.49 ms/frame`, p95 `25.6 ms`); do not build a presentation buffer around it.
- `.omp/report/renderer-latency/high-buffer-vtfrc-stop.md`: high-buffer VTFRC kept 120fps cadence
  but failed visual acceptance (judder, ghosting, banding); do not reintroduce.
- User A/B: CAS Off still judders; CAS Medium is worse. CAS amplifies, not causes, the timing fault.

## Decision

Use one VT processor (documented one-at-a-time use) and add an ordered output pacer inside
`FrameInterpolator`:

- assign a monotonic sequence to every source frame eligible for a display pair;
- process frames as early as the current single in-flight path allows;
- do not call `onOutput`/`onRealOnly` at VT completion time;
- park the completed pair under its source sequence and release pairs strictly in sequence at
  `sourceTime + 2 × 16.67 ms` (33.3 ms), paced from the display clock;
- shift emitted PTS by the same delay so Renderer telemetry and timestamps describe what is shown;
- keep CAS, queue limit, locks, display link, and shader pipeline unchanged.

This trades ~33 ms extra video latency for stable pair spacing. If live AV offset is unacceptable,
the next bounded change is audio delay; it is not bundled into this step.

## Affected files

- `Sources/FramePlanning/FrameGenerationPlan.swift`: output-delay constant and target-time helper.
- `Sources/FramePlanning/FramePairOrder.swift`: pure ordered-release policy.
- `Sources/PS5Stream/FrameInterpolator.swift`: sequence assignment, pair parking, timer drain.
- `Tests/FramePlanningTests/FramePairOrderTests.swift`: red-first policy tests.
- `.omp/report/frame-generation/ordered-llfi-pair-pacer/report.md`: live evidence and decision log.
- `memory-bank/state/activeContext.md`, `memory-bank/state/progress.md`: current status.

## Steps

1. Write failing tests for target time and ordered release; verify RED.
2. Implement the pure policy and plan helper; verify GREEN.
3. Wire the pacer into `FrameInterpolator` with timer start/stop/reset; keep production diff bounded.
4. Build, focused tests, full tests, app package.
5. Self-launch with CAS on and explicit `--screen builtin`; require `shown ~120`, `no_pend 0`,
   `emit gap` no longer dominated by 30–52 ms, and no local-motion/cadence regression.
6. Update report/memory; no commit without explicit authorization.

## Risks

- Added latency may be perceptible in A/V sync; measure before adding audio delay.
- Late pair can still miss its target and force a repeat; pacer prevents reordering but cannot
  create missing compute time. Two source intervals is chosen from measured p50/p95.
- `CVPixelBuffer` retention grows by at most a few pairs; session reset must clear all pending pairs.

## Success criteria

- Focused and full XCTest green after a watched RED.
- Static and live CAS-on runs keep `shown` near 120 and `present gap 8.3/8.3/8.3 ms`.
- Repeated `emit gap 30–52 ms` is replaced by normal ~16.7 ms pair enqueue spacing.
- No Step 2A Renderer/queue rewrite, no VTFRC, no CAS change.

## Outcome

Implemented and self-verified on 2026-12-05. Focused tests 4/4, combined policy tests 22/22,
full suite green, app build 99, boundary and diff checks pass. Static self-launch kept steady
`shown 119–120`, `present gap 8.3/8.3/8.3 ms`, `no_pend 0`, with only 2 residual `emit gap`
lines versus repeated 30–52 ms before the pacer. Real gameplay with CAS on remains the final
user acceptance. No commit or push.

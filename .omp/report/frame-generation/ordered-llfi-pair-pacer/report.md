# Ordered LLFI pair pacer: stable 120fps decision

Date: 2026-12-05 · Branch: `develop` · Status: implemented, self-verified, uncommitted

## Decision

Keep Apple LLFI at native 1080p and keep CAS. Do not drop to 60fps, do not reintroduce VTFRC,
and do not use two LLFI processors. Instead, add an ordered output pacer in `FrameInterpolator`:

- one VT processor, as Apple documents one-at-a-time frame processing;
- every display pair gets a monotonic source sequence;
- completed pairs are parked, then released strictly in sequence at `sourceTime + 33.3 ms`;
- both interpolated and real-only pairs use the same delayed timeline;
- Renderer, CAS, queue limit, locks, and display link are unchanged.

This trades ~33 ms extra video latency for stable pair spacing. `StreamMode` and README now say so.

## Research basis

- Apple `VTFrameProcessor`: frames are processed one at a time per session.
  https://developer.apple.com/documentation/videotoolbox/vtframeprocessor
- `.omp/report/renderer-latency/high-buffer-llfi-throughput.md`: two-processor LLFI is unstable
  (`12.68–21.49 ms/frame`, p95 completion intervals often `25.6 ms`).
- `.omp/report/renderer-latency/high-buffer-vtfrc-stop.md`: high-buffer VTFRC kept 120fps cadence
  but failed visually with judder, ghosting, and banding.
- User A/B: CAS Off still juddered; CAS Medium amplified it without changing the underlying
  `emit gap 30–52 ms`.

## TDD evidence

Red first: `FramePairOrderTests` failed because `FramePairOrder` and `pairTargetTime` did not exist.
A second live bug was caught by self-launch: the baseline frame advanced no sequence, so the pacer
waited forever for sequence 1. A new failing test `testSkippedBaselineSequenceDoesNotBlockLaterPairs`
was added before implementing `FramePairOrder.skip`.

Final results:

- `swift test --filter FramePairOrderTests`: 4/4 pass.
- `swift test --filter 'FramePairOrderTests|FrameGenerationPlanTests'`: 22/22 pass.
- `swift test`: all suites pass.
- `Tools/make-app.sh`: build 99.
- AI boundary and `git diff --check`: pass.

## Self-launch evidence

Command:

```bash
build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 \
  --windowed --screen builtin --on-quit rest
```

Artifacts: `self-launch.log` (failed baseline-sequence run) and `self-launch-2.log` (fixed run).

Fixed run over 57 HUD samples:

- `shown` steady 119–120 fps; startup sample is 0 before first pair.
- `present gap p10/p50/p95 8.3/8.3/8.3 ms` throughout steady state.
- `no_pend 0` in steady state.
- `emit gap` lines dropped from repeated 30–52 ms in the previous live user run to 2 total:
  startup `30.5 ms` and one isolated `30.2 ms` after ~26 s.
- total `skipped` across all samples: 1.
- `fi: interpolated` present; no local-motion bypass in this static no-input run.

## Scope check

Runtime diff is limited to:

- `Sources/FramePlanning/FrameGenerationPlan.swift`
- `Sources/FramePlanning/FramePairOrder.swift`
- `Sources/PS5Stream/FrameInterpolator.swift`
- `Sources/FramePlanning/StreamMode.swift`
- `Tests/FramePlanningTests/FramePairOrderTests.swift`
- `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`
- `README.md`

`Renderer.swift` has zero diff. No commit or push.

## Remaining acceptance

The pacer is statically and statically-launched verified. The decisive remaining check is the user's
real 3D gameplay with CAS on: confirm no hollow head/weapon, no visible judder, and acceptable
A/V offset from the added ~33 ms. If A/V offset is unacceptable, the next bounded change is audio
delay, not another renderer/queue rewrite.

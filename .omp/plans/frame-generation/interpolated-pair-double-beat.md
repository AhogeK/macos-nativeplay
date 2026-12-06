# Plan: Preserve interpolated pair delivery

Date: 2026-12-05 · Status: archived · Branch: `develop`

## Objective

Fix the verified regression where frame-generation HUD shows 120 fps but only 60 unique pictures
are presented. One source sequence must carry either an interpolated pair (midpoint + real) or a
real-only delivery, never both. No Renderer/queue/lock changes.

## Evidence

- `Sources/PS5Stream/FrameInterpolator.swift:457-467` parks `.output(Output)` and then
  `parkRealOnly` with the same `sequence`; `pendingPairs[sequence]` is overwritten.
- `Sources/PS5Stream/Renderer.swift:1179-1192` `onOutput` already enqueues two pictures.
- `Sources/PS5Stream/Renderer.swift:333-345` `onRealOnly` enqueues `realOnlyOutputCount`,
  which is 2 in frame-generation mode (`FrameGenerationPlan.swift:63-65`).
- User A/B: 120-mode and forced 60-mode feel the same.

## Affected files

- `Sources/FramePlanning/FramePairOrder.swift`: carry delivery kind and reject duplicate sequence.
- `Sources/PS5Stream/FrameInterpolator.swift`: enqueue one delivery per sequence; dispatch by kind.
- `Tests/FramePlanningTests/FramePairOrderTests.swift`: red test for duplicate overwrite.
- `.omp/plans/frame-generation/interpolated-pair-double-beat.md`: this plan.
- `.omp/report/frame-generation/interpolated-pair-double-beat/report.md`: final report.

## Steps

1. Add failing test: `.interpolatedPair` must survive duplicate `.realOnly` enqueue.
2. Add `FramePairDelivery` to `FramePairOrder`; make `enqueue` non-overwriting and `emit` return kind.
3. Update FI parking and drain to use delivery kind; remove duplicate real-only parking.
4. Run focused tests, full tests, build, boundary checks, live logs.
5. Update report/memory; clear todos.

## Success criteria

- Duplicate sequence cannot replace `.interpolatedPair`.
- No `.realOnly` delivery for a successful VT interpolation.
- Live 120 mode no longer shows `stage0 recv 33ms` with only real-only picture flow; present gap
  stays near 8.3 ms and unique output is two pictures per source frame.
- `Renderer.swift` zero diff; no commit or push.


## Outcome

Implemented `FramePairDelivery` and non-overwriting sequence parking. Red test added and green;
focused tests 5/5, combined 24/24, full suite green, app build 99, boundary and diff checks pass.
Post-fix self-launch was blocked by `Remote is already in use`; final user A/B remains open.
No commit or push.
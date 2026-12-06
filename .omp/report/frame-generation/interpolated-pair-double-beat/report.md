# Interpolated pair delivery: 120 HUD with 60 unique pictures

Date: 2026-12-05 · Branch: `develop` · Status: implemented, unit-verified, awaiting user A/B

## Root cause

The ordered pacer was correct about *when* to release a source frame, but wrong about *what* it
released. In the successful VT interpolation completion path, FI parked:

1. `.output(Output)` for the interpolated midpoint + real pair, then
2. `.real(...)` via `parkRealOnly` with the same `sequence`.

`pendingPairs` and the old `FramePairOrder` both treated `sequence` as one dictionary/set entry, so
the second parking overwrote the first. Renderer's `onOutput` already enqueues two pictures
(`Sources/PS5Stream/Renderer.swift:1179-1192`), but that callback never ran for those frames.
Renderer's `onRealOnly` then enqueued the same real frame twice because
`realOnlyOutputCount(frameGenerationActive:) == 2`.

Result: `shown 120`, 8.3 ms present gaps, but only 60 unique pictures per second. This exactly
matches the user's report that 120 mode and forced 60 mode feel the same.

## Fix

`FramePairOrder` now carries a delivery kind and rejects a duplicate sequence:

- `.interpolatedPair`: one source sequence -> Renderer `onOutput` -> midpoint + real.
- `.realOnly(count:)`: one source sequence -> Renderer `onRealOnly` -> duplicated real frame.

`FrameInterpolator.enqueuePending` also refuses to overwrite an already parked sequence.
`drainPairs` dispatches by delivery kind. The redundant `parkRealOnly` call after successful
interpolation was removed. No Renderer/queue/lock/display-link changes.

## TDD evidence

Red first:

```text
testDuplicateRealOnlyCannotReplaceInterpolatedPair
```

failed to compile before `FramePairDelivery` existed, then passed after the fix.

Final checks:

- `swift test --filter FramePairOrderTests`: 5/5 pass.
- `swift test --filter 'FramePairOrderTests|FrameGenerationPlanTests'`: 24/24 pass.
- `swift test`: all suites pass.
- `Tools/make-app.sh`: build 99.
- AI boundary gate and `git diff --check`: pass.
- `Renderer.swift`: zero diff.

## Runtime status

A post-fix self-launch could not connect because the console was already in use:

```text
chiaki: Reported Application Reason: 0x80108b10 (Remote is already in use)
stream: ended (Remote Play on Console is already in use)
```

The user's pre-fix run remains the decisive observation for the symptom; the code-level overwrite
is deterministic and now has a unit regression. Final user A/B is still required: stop the active
session, relaunch the rebuilt app, and confirm that fast motion shows midpoint-interpolated
frames rather than duplicate real frames.

## Scope

Changed:

- `Sources/FramePlanning/FramePairOrder.swift`
- `Sources/PS5Stream/FrameInterpolator.swift`
- `Tests/FramePlanningTests/FramePairOrderTests.swift`
- prior pacer scope in README/StreamMode/FrameGenerationPlan/tests remains.

No commit or push.

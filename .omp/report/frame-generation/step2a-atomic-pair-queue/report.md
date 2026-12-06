# Step 2A: atomic frame-pair queue cap

Status: REVERTED on 2026-12-05. On-device A/B dropped to stable 60 fps; all Step 2A runtime changes
were restored to HEAD. Only Step 1 local-motion fuse remains. Not committed.

### 16:11 rollback — root cause

The per-job rewrite removed HEAD's `queuedFrame`/`queuedPrevious` busy path. VT LLFI normally needs
17–27 ms per pair, longer than the 16.67 ms source interval. Without the queue, every new source frame
arrived while `busy` was true, tagged the in-flight job as discarded, and emitted only the real frame.
That deterministically produced `shown 60`, `fi —`, and `no_pend ~60` during motion.

Rollback: restore `FrameInterpolator.swift`, `Renderer.swift`, `Stage0Trace.swift`,
`FrameGenerationPlan.queueLimit`, and the queue-limit tests from HEAD; then reapply only Step 1.
Build, focused/full tests, app package, AI boundary, and diff check pass.
Self-launched static check (`--screen builtin`, 45 s): `shown 117–121 fps`, `no_pend 0`,
`present gap 8.3/8.3/8.3 ms`, with `fi: interpolated` and local bypass present.

## Change

- `FrameGenerationPlan.queueLimit` is 2 for frame generation and 3 for other modes.
- `Renderer.pending` uses atomic `PendingEntry` values:
  - normal interpolation: one entry holding `[T(n-0.5), F(n)]`
  - real-only bypass: one entry holding both displayed real beats, each with its own `FrameTrace`
  - non-frame-generation: one-frame entries
- A pair's first beat marks the entry in progress; its second beat is protected from eviction.
- Eviction selects only unstarted entries. Evicted or rejected entries release both pixel buffers and discard their traces; tokenized fi-pair samples are removed.
- Low latency and VSync 60 keep the original three-frame queue behavior.

## Static verification

- New queue-limit and eviction policy tests failed before implementation and pass after.
- LSP diagnostics: OK.
- `swift build`: passed.
- `swift test --filter FrameGenerationPlanTests`: 23/23 passed.
- `swift test`: passed, no failures.
- `Tools/make-app.sh`: built `build/PS5Stream.app`, version `0.2.0-fg-baseline`, build 99.
- `.omp/tools/check-ai-boundary.sh`: PASS.
- `git diff --check`: PASS.
- Two independent reviews found a real-only shared-trace / split-entry issue; it was fixed and both reviewers rechecked with no remaining findings.

## On-device results

### 15:22–15:23 and 15:29–15:30

Step 2A narrow gate passed: `queue peak 2` throughout; no sustained 50–60 ms `dec→pre` plateau; no permanent lock requiring restart. User-visible jitter remained. A drawable-reserve A/B (`presentInFlight` 3→2) reduced `draw` wait but did not improve subjective jitter, so it was reverted.

## Busy-path cadence fix (2026-12-05)

Because 60 Hz mode is smooth, the `in-gap p95` bursts are a client-side cadence problem rather than a
network defect. When VT was busy, `FrameInterpolator` queued a source frame and emitted its interpolated
pair later, after that display beat had passed. The renderer then had no ready frame on the beat.

Change: on a busy submit, emit the incoming real frame immediately, install it as the next pair baseline,
and drop the superseded in-flight VT result. No late queued pairs are generated. `discardedGeneration`
guards every shared baseline/hysteresis write and every emission point, including VT error/stale paths.

Verification: build, LSP, full XCTest suite, app package build 99, AI boundary, and diff check pass.
Two reviewers drove the generation-tagged discard design; no P0/P1 remained. On-device A/B is pending.

### 15:59 fps regression — root cause and fix

The first busy-path implementation reused the session `generation` as the discard tag. Every frame in a
session shares that value, so one busy fallback marked all subsequent in-flight jobs as superseded; they
were dropped before VT, producing `in 30–50 fps`, `no_pend 50–60`, and massive `skip no-ready` at 15:59.

Fix: `FrameInterpolator` now assigns a monotonically increasing per-job `jobID`. Busy fallback tags only the
currently in-flight job; every discard check and `finish` guard uses that job ID. `generation` remains only
the session reset guard. Full tests, packaging, AI boundary, and diff check pass. On-device A/B pending.

### 16:07 60 fps-only regression — root cause and fix

The per-job edit accidentally removed `self.active = true` from `FrameInterpolator.start()`. With `active`
false, every `submit()` took the real-only guard and VT interpolation never ran: `in 60 fps`,
`shown 60 fps`, `fi —`, `no_pend ~60`, and continuous `skip no-ready`.

Fix: restore `self.active = true` after `generation += 1`. The session guard is otherwise unchanged.
Build, full tests, app package 99, AI boundary, and diff check pass after the restoration.

### 15:34 diagnostic run

The new throttled skip log gives the root cause:

- No `render: skip throttle` lines at all: `PresentationGate` is not rejecting beats.
- Every in-run skip is `render: skip no-ready target-tick 7.8 ready 0 pending 0 pre 0 present 0/1`.
- `target-tick` is the normal 7.8–8.3 ms 120 Hz beat, so display-link phase is normal at the skip.
- When a beat is skipped, there is no frame anywhere: no ready, no pending, no pre-render in flight.
- `in-gap` p95 is repeatedly 25–27 ms and `emit gap` reaches 30–35 ms, above the 16.67 ms source interval.

Conclusion: remaining judder is upstream source-frame arrival cadence. Frame generation has no frame to interpolate or present for that beat. Renderer queue capping, eviction, and drawable caps cannot fix it.

## Current diagnostic increment

A throttled `render: skip ...` log prints at `skipThrottle` and `skipNoPending` with `target-tick`, `ready`, `pending`, `preRenderInFlight`, and `presentInFlight`. No queue, lock, display, or interpolation behavior changed in this increment.

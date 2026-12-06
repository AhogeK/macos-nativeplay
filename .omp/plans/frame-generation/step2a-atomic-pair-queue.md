# Plan: Step 2A atomic pair queue cap

Date: 2026-12-05 · Status: static-verified, pending on-device gate

## Objective

Stop the frame-generation pending queue from holding stale half-pairs and building a 50–60 ms
latency plateau that needs an app restart to clear. Keep Step 1 local-motion bypass untouched and
uncommitted.

## Affected files

- `Sources/FramePlanning/FrameGenerationPlan.swift`: `queueLimit` becomes 2 for frame generation,
  3 for other modes.
- `Sources/PS5Stream/Renderer.swift`: `pending` becomes atomic entries that hold one or two frames;
  2-entry cap; eviction skips an in-progress pair; buffers and traces closed on eviction.
- `Sources/PS5Stream/Stage0Trace.swift`: discard-aware frame trace and fi-pair sample removal.
- `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`: queue limit contract test.
- `.omp/report/frame-generation/`: implementation and verification note.

## Implementation steps

1. Add failing `queueLimit` test for 2/3.
2. Change `FrameGenerationPlan.queueLimit` to 2/3.
3. Add `PendingEntry` in `Renderer.swift` with `first`, optional `second`, and `firstConsumed`.
4. Route `enqueueInterpolated` through a single pair-enqueue path.
5. Replace pre-render dequeue with a helper that protects the second beat after first is taken.
6. Evict only unstarted entries; release buffers and discard traces outside the lock.
7. Add `FrameTrace.markDiscarded()` and `Stage0Trace.fiPairDiscard(token:)`.
8. Verify tests, build, boundary, diff check; leave uncommitted.

## Constraints

- No `FrameInterpolator`, lock-order, display-link, or Step 1 threshold changes.
- `Low latency` and `VSync 60` keep the existing 3-frame queue behavior.
- Single-frame bypass entries (`second == nil`) remain valid atomic entries.

## Success criteria

- `queue peak` reported by HUD is capped at 2 in frame generation.
- No in-progress pair is evicted between its two beats.
- Evicted entries release both `CVPixelBuffer`s and cannot record stale trace samples.
- Focused tests, full tests, build, AI boundary, and `git diff --check` pass.

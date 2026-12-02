# Plan: Frame Generation B (mailbox + stream-index phase) Date: 2026-11-28 · Status: completed

## Objective
Fix the two deterministic defects confirmed by the 60 s A-telemetry run (`sk_exp_uniq`/`sk_busy` collision double-kill wall-clock `generateCredit` starvation), without touching deadline values or adding pipeline delay (C is explicitly out).

## Affected Files
- `Sources/FramePlanning/FrameGenerationPlan.swift` — replace wall-clock credit with stream-frame-index phase eligibility.
- `Sources/FramePlanning/FramePairScheduler.swift` — add `isExpired(_:)` query.
- `Sources/FramePlanning/FramePlacement.swift` — new pure placement policy (start / hold-in-slot / pass-through / overflow).
- `Sources/FramePlanning/PresentationGate.swift` — new target-timestamp throttle gate.
- `Sources/FramePlanning/StreamDiscontinuity.swift` — new `shouldSignalDiscontinuity(framesLost:recovered:)`.
- `Sources/PS5Stream/FrameInterpolator.swift` — 1-slot waiting mailbox; placement policy drives .real/.generated branches; slot flush/promote paths.
- `Sources/PS5Stream/Renderer.swift` — use `PresentationGate` (target timestamp) instead of `tickAt - lastPresentAt`.
- `Sources/PS5Stream/StreamClient.swift` — recovered-only FEC no longer signals discontinuity.
- Tests: `FrameGenerationPlanTests` (RED written), `FramePlacementTests`, `PresentationGateTests`, `StreamDiscontinuityTests`, `FramePairSchedulerTests`, `FrameGenerationDropSimulationTests` (API update).

## Implementation Steps
1 · RED tests for stream-index phase (written, failing) + placement/gate/discontinuity tests · Test
2 · Implement planner index phase, remove `arrived`/`halfPhase`/`generateCredit` · FramePlanning
3 · Implement placement, gate, discontinuity helper, `isExpired` · FramePlanning
4 · Mailbox in FrameInterpolator: slot store/flush/promote; keep counting buckets comparable to A · FrameInterpolator
5 · Renderer gate swap; StreamClient guard · PS5Stream
6 · `git diff --check && swift build -c release && swift test --filter FramePlanningTests`
7 · Deterministic playback `/tmp/ps5-motion-phases.mov --interpolate 60`; verify no late/cooldown, shown 58–60, `hold` bucket moves, no stall · verify

## Dependencies
A telemetry run (done); expert route A→B (user-confirmed); no commit until verification passes.

## Success Criteria
- All FramePlanning tests green (existing 19 + new).
- Unique-while-generating is held in slot, never double-killed (`placeFrame` tests).
- 30 fps pattern with arrival jitter still generates; adjacent uniques (60 fps source) never generate.
- Playback: no `late results; real-only`, no input-age growth, shown 58–60, `phase_skip` ≈ 0 in 30 fps game content (60 fps source pass-through may still skip phase, which is correct).

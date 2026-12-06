# Plan: Motion phase instead of real-only bypass

Date: 2026-12-05 · Status: archived · Branch: `develop`

## Objective

Keep 120 unique displayed frames during fast local motion. Replace the blanket local-motion bypass
with a bounded VT interpolation phase closer to the current source frame, reducing stale-frame
contamination without reverting to duplicated real pictures.

## Evidence

- Prior in-game log: `fi: local motion bypass` counter rose through action; static control did not.
- `FrameGenerationPlan.shouldBypassLocalMotion` sends those frames to `onRealOnly`.
- Renderer duplicates real-only frames twice in frame-generation mode, so unique picture rate drops
  to 60 during exactly the user's problematic motion.
- Apple SDK header `VTFrameProcessor_LowLatencyFrameInterpolation.h:138-143`: `interpolationPhase`
  must be `0 < phase < 1`; `0.5` is only the midpoint example. Phase is therefore an official
  control point.

## Affected files

- `Sources/FramePlanning/FrameGenerationPlan.swift`: rename predicate to "use motion phase" and add phase policy.
- `Sources/PS5Stream/FrameInterpolator.swift`: use motion phase for VT job and generated PTS; never
  real-only-bypass for local motion alone.
- `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`: red/green tests for phase policy.
- `.omp/plans/frame-generation/motion-phase-instead-of-bypass.md`: this plan.
- `.omp/report/frame-generation/motion-phase-instead-of-bypass/report.md`: final report.

## Steps

1. Red test: motion case asks for phase 0.625, normal case phase 0.5.
2. Rename predicate and add phase function in `FrameGenerationPlan`.
3. FI computes phase, uses it in VT parameters and generated PTS, logs phase hits.
4. Focused tests, full tests, app build, boundary checks.
5. User A/B; report and memory update.

## Outcome

Superseded: the user chose smoothness over hollow protection. Phase shifting was removed; VT now
always uses midpoint 0.5. Focused tests 22/22, full suite green, app build 100, no Renderer diff.
No commit or push.

## Success criteria

- No local-motion-only path reaches `onRealOnly`.
- HUD stays 120 and action-time output is a generated picture plus real picture.
- Fast head/weapon disocclusion ghost must not regress; if it does, tune phase only.
- `Renderer.swift`, lock, queue, display link unchanged; no commit or push.

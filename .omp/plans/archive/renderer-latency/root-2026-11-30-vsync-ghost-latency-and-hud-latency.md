# Plan: VSync ghost latency, pacer grouping, and HUD latency metric

Date: 2026-11-30 · Status: completed

## Objective

Expert review found three gaps in the completed Stage 2 report: (1) VSync `total 35.0 ms` has ~10.7 ms unaccounted beyond `dec→pre + ready_wait + pres_c→pres`; (2) pacer_hold grouping used the wrong threshold; (3) `presentedTime == 0` was misreported as “seconds with fallback” instead of per-second frame counts. Also: HUD must show decode→screen latency as its primary number.

## Affected Files

- `Sources/FramePlanning/StagePhaseTiming.swift`: add `preRenderEncode` and `presentEncode` durations.
- `Tests/FramePlanningTests/StagePhaseTimingTests.swift`: red-first tests for the two new durations.
- `Sources/PS5Stream/Stage0Trace.swift`: emit `pre_enc` and `pres_enc`; expose valid `total` p50/p95 for HUD.
- `Sources/PS5Stream/Renderer.swift`: mark present taken at the correct boundary if needed; feed HUD from valid `total`.
- `Sources/PS5Stream/HUDView.swift`: label `Latency (Dec→Screen)`.
- `.omp/report/2026-11-30/...`: corrected analysis and new instrumentation results.
- `plans/2026-11-30-vsync-ghost-latency-and-hud-latency.md`: this plan.

## Implementation Steps

1. Re-analyze existing log: `enc`/`draw` in VSync, pacer_hold `==0` vs `>=3`, zero frames per second.
2. Add failing tests for `preRenderEncode` and `presentEncode`; run red, then implement.
3. Wire `pre_enc`/`pres_enc` into Stage 0 summary; verify `markPresentTaken` is before nextDrawable.
4. Change HUD primary metric to valid `total` with label `Latency (Dec→Screen)`.
5. Build/test, local smoke, update report with corrected data and new instrumentation.
6. Ask user about Adaptive Sync / Scanline Sync path only after data is complete.

## Dependencies

- Existing real log `~/Library/Logs/PS5Stream.log` (user session 01:28–01:38).
- User may need one short VSync rerun with new instrumentation if `pres_enc` cannot be derived from existing `draw`/`enc`.

## Success Criteria

- VSync latency ledger closes: every term between `decodedAt` and `presentedTime` is visible.
- Report no longer mislabels zero counts; pacer grouping uses `==0` vs `>=3`.
- HUD shows `total` p50/p95 under `Latency (Dec→Screen)`.
- Tests pass, build passes, no commit.

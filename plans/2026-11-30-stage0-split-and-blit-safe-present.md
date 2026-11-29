# Plan: Stage 0 timing split and framebufferOnly-safe present

Date: 2026-11-30 · Status: completed

## Objective

Address the expert's two pre-acceptance blockers: (1) prove whether `framebufferOnly = true` is compatible with the current drawable copy path and remove the blit hazard; (2) split Stage 0 telemetry so `qwait` no longer hides the VSync ready wait, add `dec→pre`, `ready_wait`, `pres_c→pres`, and a `pacer_hold` counter. Do not change pacing or frame selection.

## Affected Files

- `Sources/FramePlanning/StagePhaseTiming.swift`: new pure phase-duration math.
- `Tests/FramePlanningTests/StagePhaseTimingTests.swift`: test-first spec for the phase math.
- `Sources/PS5Stream/Stage0Trace.swift`: new FrameTrace marks, sample arrays, summary labels.
- `Sources/PS5Stream/Renderer.swift`: mark present take/commit, pacer_hold counter, replace blit encoder with render-pass copy shader.
- `.omp/report/2026-11-30/*.md` and `.omp/report/index.md`: follow-up report for expert.
- `plans/2026-11-30-stage0-split-and-blit-safe-present.md`: this plan.

## Implementation Steps

1. Write failing StagePhaseTiming tests; run red.
2. Implement StagePhaseTiming; run green.
3. Add FrameTrace marks (`presentTakenAt`, `presentCommittedAt`) and Stage0Trace `ready_wait` / `pres_c→pres` samples; relabel `qwait` as `dec→pre` in summary.
4. Mark present take in both VSync and low-latency paths; mark present commit in `presentReady`; add `pacer_hold` per-second counter.
5. Replace `MTLBlitCommandEncoder` drawable write with a 1:1 fragment render pass using a copy pipeline; keep `framebufferOnly = true`.
6. `swift test` + `swift build` + release app build; local clip smoke; verify `Direct` via log/Metal HUD if possible.
7. Write follow-up report; update index; clear todos.

## Dependencies

- Existing `FramePlanning` module and tests; Metal pipeline setup in `Renderer.init`.
- No new external dependencies.

## Success Criteria

- Tests pass, including new failing-first phase tests.
- `framebufferOnly = true` and no `makeBlitCommandEncoder` writing to a drawable.
- Summary emits `dec→pre`, `ready_wait`, `pres_c→pres`, `pacer_hold`; VSync ready wait is visible.
- Local clip runs at 60 fps in both modes without freeze; no new Metal validation errors.
- Report updated; no commit.
## Outcome

- Removed the `MTLBlitCommandEncoder` drawable write; kept `framebufferOnly = true` and switched to a 1:1 render-pass copy (`copyfrag` + `copyPipeline`).
- Added `StagePhaseTiming` with red-first tests; Stage 0 now emits `dec→pre`, `ready_wait`, `pres_c→pres`, and `pacer_hold`.
- Corrected the HUD label to `Pre-render P50/P95`; the metric choice remains an expert question.
- Full tests and release build pass; low-latency local smoke is clean. Two independent reviews passed with no blocking findings.
- Follow-up report: `.omp/report/2026-11-30/stage2-expert-feedback-timing-split-and-framebuffer.md`.

## Lessons

- `asyncAfter` on a serial queue with a never-returning work block cannot fire; use a global queue for wakeups.
- A `framebufferOnly = true` drawable must only be a render-target attachment, never a blit/compute target.
- Telemetry names must state the measured boundary; `qwait` previously hid the VSync ready wait behind a decode→pre-render label.

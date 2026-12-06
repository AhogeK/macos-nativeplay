# Motion phase instead of real-only bypass

Date: 2026-12-05 · Branch: `develop` · Status: implemented, awaiting user action A/B

## Problem

After the pair-delivery fix, static frame generation visibly changed but action did not. The
remaining cause is `FrameGenerationPlan.shouldBypassLocalMotion`: during fast local motion it sent
the frame to `onRealOnly`, and Renderer duplicates real-only frames twice in frame-generation mode.
That preserves HUD `shown 120` but keeps unique picture rate at 60 during exactly the motion the
user cares about.

## Decision

Do not blankly bypass VT on local motion. Keep the same detection thresholds, but use an Apple
supported non-midpoint interpolation phase:

- normal frames: `interpolationPhase = 0.5`
- local-motion frames: `interpolationPhase = 0.75`

The generated frame remains a real VT output and a unique picture; phase 0.75 weights the current
source more heavily than the stale previous frame, reducing the old-frame contribution that causes
head/weapon disocclusion ghosts. Generated PTS now follows the selected phase.

Research basis:

- Apple SDK header
  `VTFrameProcessor_LowLatencyFrameInterpolation.h:138-143`: phase must be greater than 0 and less
  than 1; 0.5 is only the midpoint example.
- Prior in-game log: local-bypass counter rose continuously through action and not in static
  control; bypass path is the only action-time route back to duplicated real pictures.

This is an experiment with a bounded parameter, not a claim that all disocclusion artifacts are
gone. If artifacts return, tune phase within `(0.5, 1)`; do not reinstate whole-frame bypass.

## Change

- `FrameGenerationPlan.shouldBypassLocalMotion` renamed to `shouldUseMotionCompensatedPhase`.
- Added `motionCompensatedPhase = 0.625` after cadence follow-up.
- Added `interpolationPhase(useMotionCompensatedPhase:)`.
- FI no longer excludes local-motion frames from VT; it passes the selected phase to
  `VTLowLatencyFrameInterpolationParameters` and uses it for generated PTS.
- Throttled log changed to:
  `fi: motion-compensated phase 0.625 N (sad ... peak ...)`.
- Renderer, lock, queue, display link: unchanged.

## Verification

Red first: `testLocalMotionPeakUsesMotionCompensatedPhase` failed before the policy existed, then
passed.

Final checks:

- `swift test --filter 'FramePairOrderTests|FrameGenerationPlanTests'`: 24/24.
- `swift test`: all suites pass.
- `Tools/make-app.sh`: build 99.
- AI boundary and `git diff --check`: pass.
- `Renderer.swift`: zero diff.
- Static self-launch: 38 HUD samples, steady shown 119-120, present p50 8.3 ms, `no_pend 0`,
  3 emit-gap lines, 1 interpolation, 0 motion-phase hits as expected without action.
- Own self-launched app process: none left.

User acceptance still required: run the rebuilt app with CAS on and confirm that action-time
motion now has 120 unique frames rather than the previous 60-feel. Watch for hollow head/weapon.

No commit or push.

## Cadence follow-up

Phase 0.75 removed hollow artifacts in the user's A/B but still felt closer to 60 during fast
camera rotation. Renderer pacing uses only the display-link target clock
(`Renderer.swift:892-946`), so generated PTS does not create extra display beats. A phase `p`
spaces the two pictures in a source interval by `p × 16.67 ms` and `(1-p) × 16.67 ms`:

- `p = 0.75`: 12.50 / 4.17 ms, deviation ±4.17 ms from the 8.33 ms beat.
- `p = 0.625`: 10.42 / 6.25 ms, deviation ±2.08 ms.
- `p = 0.5`: 8.33 / 8.33 ms, even cadence but maximum stale-previous contribution.

0.625 halves the cadence asymmetry while still reducing previous-frame contribution from 50% to
37.5%. It is not expected to match idle smoothness perfectly: an LLFI midpoint is an estimate and
cannot add real 120 Hz motion information to a 60 Hz source. If artifacts stay absent and cadence
still feels uneven, the next bounded experiment is phase 0.5; do not change Renderer/queue/locks.

Build 100 passed 24/24 focused tests, full suite, boundary gate, and `git diff --check`. A repeat
static self-launch was blocked by `Remote is already in use`; no own app process remained.

## Smoothness-first decision

The user chose smoothness over hollow protection. Local-motion phase detection and phase shifting
are removed. VT now always requests `interpolationPhase: [0.5]` and uses the true midpoint PTS,
giving even 8.33 / 8.33 ms picture spacing inside each source interval. The local SAD grid,
phase counters, phase log, and `FrameGenerationPlan` phase policy were deleted; global SAD still
feeds static/scene-cut bypass.

Current uncommitted scope: `FrameGenerationPlan.swift`, `FrameInterpolator.swift`,
`FrameGenerationPlanTests.swift`. Focused tests now 22/22, full suite green, app build 100,
boundary and diff checks pass. `Renderer.swift` remains zero diff. Static self-launch was again
blocked by `Remote is already in use`; no own app process remained.

This intentionally accepts possible hollow-head/weapon recurrence under fast local motion. If it
returns, the tradeoff must be revisited rather than silently reintroducing phase shift.

## Final review seal

Code-review fixed point: `HEAD = 6ba0d42`. Standards: zero hard blockers; judgement-only notes were
an inline midpoint duplicate of `FrameGenerationPlan.midpoint`, an unused midpoint helper/test, a
bare `0.5` literal, and no deterministic VT-bound phase/PTS test. Spec: zero findings; the patch
matches the smoothness-first decision and leaves no safe, in-scope smoothness improvement
unimplemented. Both axes concluded that phase 0.5 with matching midpoint PTS is the terminal
smoothness configuration. No further runtime change was made. No commit or push.

# Step 1: local motion fuse

Status: implemented, static-control verified, in-game log verified; visual outcome pending user confirmation.

## Change

Only two runtime areas changed:

- `Sources/FramePlanning/FrameGenerationPlan.swift`
  - Added `localMotionPeakThreshold = 0.25`, `localMotionRatioThreshold = 3.0`, and
    `localMotionMinimumGlobalSad = 0.01`.
  - Added `shouldBypassLocalMotion(globalSad:localPeakSad:)`, requiring both an absolute local peak
    and a peak/global ratio, while deferring global hard cuts to the existing SAD gate.
- `Sources/PS5Stream/FrameInterpolator.swift`
  - Replaced single 6×6 global SAD sampling with `lumaSADMetrics`, returning global SAD and a
    16×9 grid local peak from step-4 luma sampling.
  - Local peak is the mean of the top three cells.
  - When local motion trips, the current frame bypasses LLFI and emits the real frame, avoiding
    disocclusion ghosts from a turning head or fast local object.
  - Throttled count log: `fi: local motion bypass N (sad ... peak ...)`.

`Renderer.swift`, lock structure, presentation path, and display link were not touched.

## Verification

- Focused policy tests: 19/19 passed, including:
  - low global SAD + high local peak bypasses
  - small local peak does not bypass
  - high global SAD is left to the existing scene-cut gate
- Full `swift test`: passed.
- `Tools/make-app.sh`: rebuilt `build/PS5Stream.app`.
- Static PS5 UI live control (`static-control.log`):
  - `in 118–127 fps`, `shown 117–120 fps`
  - `present gap 8.3 / 8.3 / 8.3 ms`
  - no decode stall, no lock wait, no crash
  - no local bypass log fired, as expected without fast local motion

## Pending user validation

Fast head rotation / weapon swing in-game must be checked. The acceptance signal is:

- no hollow head / transparent tear / entity loss at fast local motion
- local bypass count appears in the log
- normal camera motion still triggers interpolation

If the fuse never trips during the problematic motion, thresholds need a second small tuning pass.

## In-game log analysis (2026-12-05)

The user supplied a long `swift run PS5Stream` capture covering 14:14–14:43. The fuse fired
continuously: the throttled counter reached `fi: local motion bypass 426` during the session.
Sampled 57 bypass lines:

- `sad`: min 0.0005, p50 0.0432, p90 0.1063, max 0.1432.
- `peak`: min 0.2502, p50 0.3143, p90 0.5160, max 0.6087.
- 21/57 sampled peaks were >=0.35; 10/57 were just above the 0.25 gate.

Therefore lowering `localMotionPeakThreshold` is not supported by this run. The gate already trips
on the fast-motion scenes, including high-global-SAD cases such as `sad 0.1432 peak 0.5072` and
low-global-SAD cases such as `sad 0.0005 peak 0.3236`. The feared ratio self-suppression did not
appear in these logs.

Runtime stayed playable: after each defocus/resume the HUD returned to `in ~119–123 fps`,
`shown ~118–120 fps`, and `present gap 8.3 / 8.3 / 8.3 ms`. No sustained decode stall or 0-fps
lockup was observed.

The log proves the fuse fires, not that the transparent-head artifact is gone. If the artifact
still appears during the same motion, the remaining issue is mask/artifact mechanism, not threshold
calibration; do not lower the threshold on this evidence.

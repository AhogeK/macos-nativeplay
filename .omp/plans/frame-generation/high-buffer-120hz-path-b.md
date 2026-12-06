# Plan: High-buffer 120Hz Path B VTFRC probe

Date: 2026-12-04 · Status: completed · Branch: `develop`

## Objective

After Path A showed unstable Apple LLFI throughput, check the non-LLFI
`VTFrameRateConversionConfiguration` on the same 1080p SDR fixtures. Decide whether Apple's
quality-prioritized frame-rate conversion can sustain the `<= 15.0 ms/frame` high-buffer gate.
No App runtime code is changed.

## Affected files

- `.omp/tools/vt-frc-throughput-probe.swift`: standalone CLI with capability, normal/quality,
  1/2-in-flight, and optional render-load modes.
- `.omp/tools/vt-frc-throughput-probe-test.py`: contract test.
- `.omp/report/renderer-latency/high-buffer-vt-frc.md`: measured decision report.
- `.omp/plans/frame-generation/high-buffer-120hz-path-b.md`: this plan.
- `memory-bank/state/activeContext.md`, `memory-bank/state/progress.md`: status updates after results.

## Implementation steps

1. Confirm `VTFrameRateConversionConfiguration` exists in the macOS 27 SDK and exposes normal
   and quality priorities.
2. Reuse the Path A fixture loader, pixel-buffer pools, attachments, render-load worker, and
   percentile/result JSON shape.
3. Replace LLFI session setup and parameters with frame-rate-conversion configuration and
   `sourceFrame`/`nextFrame` parameters using interpolation phase `0.5`.
4. Add `--quality normal|quality`, `--pipeline 1|2`, and `--render-load 0|1`.
5. Export capability, throughput, p50/p95, render cadence, and error fields.
6. Run the 1080p matrix: quality × pipeline × render load. If any quality arm is stably below
   `15.0 ms/frame`, export a 1:1 visual strip against Off / Classic+CAS / LLFI / FRC; otherwise
   record STOP and keep RIFE-lite as the next candidate.

## Constraints

- This probe changes no App runtime code, no master branch, and no public docs.
- Keep 60Hz Low latency as the default safe path.
- All outputs stay under `.omp/` or `/tmp`; remove temporary compiled binaries.
- No commit without explicit user authorization.

## Success criteria

- Probe compiles against macOS 27 and reports zero processing errors.
- Capability output records supported revisions and pixel formats.
- Contract test validates fields, labels, render cadence, and finite positive timings.
- Report states a clear GO/STOP against the `<= 15.0 ms/frame` sustained gate.

## Risks

- VTFRC may be heavier than LLFI; a STOP here is still a useful quality-path boundary.
- Quality visual comparison requires an LLFI/FRC cached output path; only add it after the
  throughput gate passes.

## Result

GO to a bounded high-buffer implementation study under
`.omp/design/frame-generation/high-buffer-vtfrc-runtime.md`. Quality-prioritized 2-in-flight VTFRC sustained
`14.59–14.61 ms/frame` across two 3000-frame runs; normal sustained `12.23–12.24 ms/frame`. All runs
had zero errors and confirmed `8.31–8.32 ms` render cadence. HUD and motion strips show FRC quality
preserves more gradient than LLFI but stays below Off; no visible HUD damage. Evidence:
`.omp/report/renderer-latency/high-buffer-vt-frc.md`.

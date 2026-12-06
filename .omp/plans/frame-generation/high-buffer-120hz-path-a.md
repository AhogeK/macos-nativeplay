# Plan: High-buffer 120Hz Path A throughput probe

Date: 2026-12-04 · Status: completed · Branch: `develop`

## Objective

Decide whether Apple 1080p LLFI can sustain 120Hz output when operation latency is not a hard
constraint. Measure serial and 2-in-flight throughput with and without a simulated 120Hz Metal
render load before changing any App presentation architecture.

## Affected files

- `.omp/tools/vt-llfi-throughput-probe.swift`: standalone CLI; 1 or 2 LLFI processors; optional
  concurrent render load; JSON throughput evidence.
- `.omp/tools/vt-llfi-throughput-probe-test.py`: contract test.
- `.omp/report/renderer-latency/high-buffer-llfi-throughput.md`: measured decision report.
- `.omp/plans/frame-generation/high-buffer-120hz-path-a.md`: this plan.
- `memory-bank/state/activeContext.md`, `memory-bank/state/progress.md`: current status updates.

## Implementation steps

1. Load 30-frame 1080p `420v` fixtures and create strict resolved IOSurface source/destination
   pools for each processor lane.
2. Run `--pipeline 1` as the serial baseline and `--pipeline 2` with two independent
   `VTFrameProcessor` sessions and buffer sets.
3. Record steady wall-clock throughput (`elapsed / frames`), completion interval p50/p95, errors,
   and per-frame wall timings after warmup.
4. Add `--render-load 1`: a 1920×1080 RGBA16F Metal copy dispatched every `8.33 ms` on a separate
   command queue, with completion timing and bounded in-flight work.
5. Contract-test JSON fields, zero errors, positive throughput, and pipeline labels.
6. Run 1080p matrix: pipeline 1/2 × render-load 0/1. Decide whether steady throughput is
   `<= 15.0 ms/frame`, the high-buffer Path A gate.

## Constraints

- This probe changes no App runtime code and no master branch; no commit.
- Keep 60Hz Low latency as default; this is evidence for an independent high-buffer mode.
- All outputs stay under `.omp/` or `/tmp`.

## Success criteria

- Two pipeline modes and render-load modes complete with zero processing errors.
- Report states whether Apple LLFI reaches `<= 15.0 ms/frame` and whether the App's extra
  `~5.6 ms` is reproduced by concurrent render load.
- Boundary, diff, contract, and document line-length checks pass.

## Result

Path A is STOP as an unstable throughput engine. The first 300-frame matrix was `16.88–17.90 ms/frame`;
the corrected 300-frame repeat was `14.21–15.02 ms/frame` with confirmed `8.30–8.31 ms` render
dispatch cadence; the 3000-frame matrix spanned `12.68–21.49 ms/frame`, and a confirmation rerun
again hit `17.49 ms/frame`. p95 completion intervals often reached `25.6 ms`. A single
2-in-flight/load run reached `12.68 ms/frame`, but the same configuration later reached p95
`25.66 ms`. Do not build the presentation buffer around Apple 1080p LLFI. Evidence:
`.omp/report/renderer-latency/high-buffer-llfi-throughput.md`.

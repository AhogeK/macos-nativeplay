# High-buffer 120Hz Path A: Apple LLFI throughput

Date: 2026-12-04 · Status: measured · Gate: steady throughput `<= 15.0 ms/frame`

## Purpose

Decide whether Apple 1080p LLFI can sustain high-buffer 120Hz output when operation latency is no
longer the constraint. This probe itself does not change App runtime code. It measures throughput
with one or two independent `VTFrameProcessor` instances and with an optional simulated 120Hz
Metal render load.

## Tool

- `.omp/tools/vt-llfi-throughput-probe.swift`
- `.omp/tools/vt-llfi-throughput-probe-test.py`
- Plan: `.omp/plans/frame-generation/high-buffer-120hz-path-a.md`

The probe uses real 30-frame PS5 `scene4-motion` `420v` fixtures, strict resolved IOSurface source
and destination pools, 20 warmup frames, and 300 timed frames. For `--pipeline 2`, two processors
process interleaved frames. The render load writes a 1920×1080 RGBA16F texture every `8.33 ms` on
a separate Metal queue with bounded serial in-flight work. `renderTimingsMs` records command-buffer
work duration; `renderIntervalsMs` records the gap between dispatch attempts.

## First 300-frame matrix

| Variant | Errors | Wall / frame | Output fps | Completion p50/p95 | Frame p50/p95 | Render p50/p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1-in-flight, no render load | 0 | 17.90 ms | 55.86 | 15.14 / 25.67 ms | 15.12 / 25.65 ms | — |
| 1-in-flight, render load | 0 | 17.89 ms | 55.89 | 15.16 / 25.81 ms | 15.14 / 25.77 ms | 0.61 / 0.92 ms |
| 2-in-flight, no render load | 0 | 17.85 ms | 56.02 | 12.82 / 25.70 ms | 38.15 / 38.49 ms | — |
| 2-in-flight, render load | 0 | 16.88 ms | 59.24 | 12.81 / 25.63 ms | 38.03 / 38.49 ms | 0.58 / 0.66 ms |

The first matrix lacked cadence measurement. After adding `renderIntervalsMs`, a corrected
300-frame matrix measured render dispatch p50 `8.30–8.31 ms`, confirming the load really was
applied at the intended 120 Hz cadence. That repeat measured wall/frame `14.21–15.02 ms`;
2-in-flight was at the low end and 1-in-flight was at the gate.

## Sustained 3000-frame matrix

| Variant | Wall / frame | Completion p50/p95 | Frame p50/p95 | Render p50/p95 | Render interval p50 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1-in-flight, no load | 14.80 ms | 14.25 / 15.80 ms | 14.22 / 15.73 ms | — | — |
| 1-in-flight, load | 21.49 ms | 25.42 / 25.98 ms | 25.40 / 25.95 ms | 0.43 / 1.01 ms | 8.33 ms |
| 2-in-flight, no load | 14.85 ms | 12.70 / 25.61 ms | 25.42 / 38.44 ms | — | — |
| 2-in-flight, load | 12.68 ms | 12.67 / 12.85 ms | 25.32 / 25.59 ms | 0.59 / 1.06 ms | 8.31 ms |

A confirmation rerun measured 1-in-flight/no-load at `17.49 ms/frame` (completion p95 `25.78 ms`)
and 2-in-flight/load at `14.83 ms/frame` (completion p95 `25.66 ms`). The 2-in-flight/load arm
passed once at `12.68 ms/frame`, but the same configuration later hit a `25.66 ms` p95 completion
interval. The gate is therefore unstable, not cleanly passed.

## Decision

Path A does not pass the `<= 15.0 ms/frame` high-buffer throughput gate reliably. Apple LLFI can
occasionally reach the gate in the median, but sustained and repeated runs alternate between
roughly `14 ms` and `21 ms` wall/frame, and p95 completion intervals often reach `25.6 ms`. Two
independent processors sometimes improve the median, yet per-lane frame time rose to about
`25–38 ms` and did not provide a stable aggregate gain. The simulated 0.6 ms render load was
confirmed at `8.31–8.33 ms` dispatch cadence; it did not reproduce the App's extra `~5.6 ms`,
whose cause remains unconfirmed.

Consequences:

- Do not build the 4–6 frame presentation buffer around 1080p Apple LLFI.
- Keep 60Hz Low latency as the default safe path.
- For a high-buffer mode that preserves quality, evaluate non-LLFI engines next: first check
  `VTFrameRateConversionConfiguration`, then RIFE-lite style neural flow at reduced resolution
  plus 1080p warp. Corrected handwritten Metal flow remains a lower-quality fallback candidate.

This probe did not edit App runtime code and did not commit.

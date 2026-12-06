# Isolated VT LLFI cost probe

Date: 2026-12-04 · Build: 96 · Status: measurement complete

## Purpose

Remove `Renderer`, frame pacing, display Link, and presentation queues. Measure only
`VTFrameProcessor` low-latency interpolation using 30 real PS5 `420v` frames, 20 warmup iterations,
and 300 timed iterations. No App runtime code was changed.

## Tool

- `.omp/tools/vt-llfi-probe.swift`
- `.omp/tools/vt-llfi-probe-test.py`
- Plan: `.omp/plans/vt-llfi-isolated-probe.md`

The CLI allocates IOSurface-backed source/destination pools from the configuration attributes,
writes BT.709/Left attachments, preloads the 30 fixtures, and runs serial `process` calls. Four
source variants are supported: `resolved`, `raw`, `decoder`, and `copy`. Two process APIs are
supported: completion handler and Metal command buffer.

Apple's docs and Xcode 27.2 SDK confirm that `420v` is the supported SDR format, buffers must be
IOSurface-backed, callers should resolve configuration attributes with
`CVPixelBufferCreateResolvedAttributesDictionary`, and outputs are read-only until completion.
The Metal command-buffer API inserts processing into an existing command buffer but does not
promise zero CPU/GPU synchronization.

## 1080p results

All runs: 1920x1080, SDR `420v`, zero errors, 300 timed frames, attachments match.

| Variant | API | Source mode | Dispatch | p50 | p95 | p99 | max |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: |
| strict attrs | completion | resolved | main/default | 14.08 | 14.63 | 14.99 | 15.04 ms |
| strict attrs | completion | decoder | main/default | 14.08 | 14.89 | 15.22 | 15.45 ms |
| strict attrs | completion | copy | main/default | 14.34 | 14.80 | 15.10 | 15.31 ms |
| strict attrs | Metal | resolved | main/default | 14.10 | 14.84 | 15.18 | 15.39 ms |
| raw attrs | completion | raw | main/default | 14.21 | 14.83 | 15.23 | 15.29 ms |
| raw attrs | completion | raw | userInitiated | 14.07 | 14.62 | 14.84 | 15.17 ms |
| strict attrs | completion | resolved | userInitiated | 14.15 | 14.96 | 15.20 | 15.96 ms |
| strict attrs | completion | resolved | utility | 14.19 | 15.06 | 15.25 | 16.22 ms |
| raw attrs | Metal | raw | userInitiated | 14.18 | 14.77 | 15.07 | 15.49 ms |

The copy variant's median CPU plane-copy overhead is `0.08 ms`. Metal encoding is about
`0.02 ms`; the total is dominated by waiting for command-buffer completion.

## 720p calibration

| Variant | p50 | p95 | p99 | max |
| --- | ---: | ---: | ---: | ---: |
| completion / resolved | 3.89 | 3.96 | 3.99 | 4.02 ms |
| completion / raw / userInitiated | 3.87 | 3.96 | 4.01 | 4.03 ms |
| Metal / resolved | 3.94 | 4.02 | 4.05 | 4.14 ms |

1080p is about `3.6x` slower than 720p, greater than the `2.25x` pixel-area ratio. The cost
therefore scales superlinearly with frame size, consistent with model/compute bandwidth plus fixed
scheduling cost. It is not explained by attribute resolution, source pool shape, attachments,
or the chosen process API.

## Decision

This is **branch B with a partial mitigation**:

- The App's `19.70/24.08 ms` FI cost is not caused by a simple API misuse, unresolved attributes,
  or decoder-buffer copying. Isolated raw/strict/decoder/copy/Metal variants all cluster at
  `14.1–14.3 ms` p50 and `14.6–15.1 ms` p95.
- Apple's black-box 1080p LLFI floor on this M2 Max is about `14 ms` p50, above the `< 12 ms`
  hard line and close to the `16.67 ms` source period. It cannot provide a reliable 60→120 Hz
  budget once normal render contention is added.
- The extra `5–10 ms` seen in the App is consistent with sharing the GPU/Metal pipeline with
  rendering; `fiMs` is wall time to callback, not isolated kernel time.
- Metal command-buffer insertion does not remove the cost; it only moves completion into command
  buffer execution.

Do not rewrite scheduler queues next. Either pursue a lower-cost custom/interpolator path or
downscale the input to LLFI (a separate product decision). Keep the current 60 Hz low-latency
path as the safe baseline.

No commit was made.

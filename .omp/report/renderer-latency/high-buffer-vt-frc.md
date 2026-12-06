# High-buffer 120Hz Path B: Apple VTFRC

Date: 2026-12-04 · Status: measured · Gate: sustained `<= 15.0 ms/frame`

## Purpose

After Path A showed unstable LLFI throughput, check whether Apple's non-low-latency frame-rate
conversion can sustain high-buffer 120Hz while preserving quality. This probe changes no App
runtime code.

## Capability

macOS 27 exposes `VTFrameRateConversionConfiguration` with normal and quality priorities, revision
1, and one 1080p source/destination pixel format: `RGhA` (`kCVPixelFormatType_64RGBAHalf`, code
`1380411457`). The probe converts real `420v` fixture frames into `RGhA` with
`VTPixelTransferSession`, then converts generated `RGhA` frames back to `420v` for visual strips.

## Throughput

| Variant | Errors | Wall / frame | Output fps | Completion p50/p95 | Frame p50/p95 | Render cadence p50 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Normal, 1-in-flight | 0 | 23.13 ms | 43.24 | 22.83 / 25.61 ms | 22.81 / 25.57 ms | — |
| Normal, 1-in-flight, load | 0 | 22.97 ms | 43.54 | 22.66 / 26.37 ms | 22.63 / 26.30 ms | 8.30 ms |
| Normal, 2-in-flight | 0 | 12.39 ms | 80.72 | 12.34 / 15.21 ms | 24.90 / 27.29 ms | — |
| Normal, 2-in-flight, load | 0 | 12.30 ms | 81.33 | 12.31 / 14.94 ms | 24.59 / 27.38 ms | 8.32 ms |
| Quality, 1-in-flight | 0 | 31.43 ms | 31.82 | 31.23 / 35.87 ms | 31.20 / 35.82 ms | — |
| Quality, 1-in-flight, load | 0 | 31.38 ms | 31.87 | 31.61 / 35.17 ms | 31.58 / 35.14 ms | 8.30 ms |
| Quality, 2-in-flight | 0 | 14.72 ms | 67.95 | 14.55 / 17.91 ms | 29.24 / 32.19 ms | — |
| Quality, 2-in-flight, load | 0 | 14.66 ms | 68.20 | 14.66 / 17.69 ms | 29.21 / 31.56 ms | 8.31 ms |

Sustained 3000-frame repeats with 2-in-flight and render load:

| Quality | Repeat | Wall / frame | Completion p50/p95 | Render cadence p50 |
| --- | ---: | ---: | ---: | ---: |
| Normal | 1 | 12.24 ms | 12.41 / 14.70 ms | 8.32 ms |
| Normal | 2 | 12.23 ms | 12.39 / 14.71 ms | 8.31 ms |
| Quality | 1 | 14.59 ms | 14.74 / 16.97 ms | 8.32 ms |
| Quality | 2 | 14.61 ms | 14.75 / 17.04 ms | 8.32 ms |

All eight matrix runs and all four sustained runs had zero errors. Quality 2-in-flight is stable at
`14.59–14.61 ms/frame`; normal 2-in-flight is stable at `12.23–24 ms/frame` and has more headroom.
Per-lane frame time is about `24–31 ms` because each lane handles interleaved submissions; aggregate
completion rate is what matters for the high-buffer output queue.

## Visual check

Generated `repeat / LLFI / FRC-quality` 1:1 strips and 30-frame videos:

- `.omp/research/restoration/restoration-b-v3/high-buffer-frc-hud/`
- `.omp/research/restoration/restoration-b-v3/high-buffer-frc-quality/`

At frame 015, HUD text and controller glyphs remain readable in FRC quality with no visible
stroke breaks or double images. On the same HUD ROI, top-1% luma gradient is Off `114`, LLFI `110`,
FRC `112`; FRC preserves more edge contrast than LLFI but does not exceed Off. On `scene4-motion`,
Off `74`, LLFI `67`, FRC `69`. Visual inspection of the 1:1 crops shows no obvious FRC-specific
ghosting, but also no dramatic detail gain. The generated strips use an `RGhA → 420v`
conversion, so a real pipeline output may differ slightly.

## Decision

**GO for a bounded high-buffer implementation study using quality-prioritized VTFRC with two
processors and a buffered presentation queue.** It is the only Apple engine measured here that
stably meets the throughput gate while preserving HUD text and scene structure. Normal priority has
more headroom and should be exposed as a cheaper option. Do not repurpose the low-latency path;
this remains an independent mode with explicit default-off selection and its own budget guard.
RIFE-lite remains a fallback if real app integration exposes hidden scheduling cost.

## Runtime transition checks

The probe originally used `.sequential`. Controlled 1000-frame runs at quality/2-in-flight/render
load compared submission modes: `.sequential` was `14.50–14.53 ms/frame`, `.random` was
`15.26–15.45 ms/frame`, and `.sequentialUnchanged` reported `0.01 ms/frame` because it reuses
unchanged references and does not perform equivalent work. Runtime design therefore uses
`.sequential` per lane, keeps `.random` only for discontinuity recovery, and forbids
`.sequentialUnchanged`.

Source conversion from limited-range BT.709 `420v` to VTFRC `RGhA` costs p50 `0.196 ms` and p95
`0.490 ms` over 300 conversions. A color probe measured `Y=16 -> 0.0`, `Y=128 -> 0.51367`, and
`Y=235 -> 1.00391`, so `RGhA` is full-range display-referred RGB and must not pass through the SDR
inverse-transfer present shader again.

# Route 2: low-resolution flow + 1080p warp

Date: 2026-12-04 · Status: draft · Branch: `develop`

## Intent

Evaluate whether a low-resolution motion field plus a full-resolution 1080p bidirectional warp
can provide a real-time 60→120 Hz path without relying on Apple's 1080p black-box LLFI. This is
an offline evidence gate only. Do not change `Renderer`, `FrameInterpolator`, queue policy, or any
runtime presentation path until both compute and visual gates pass.

## Goals

- Measure the complete GPU/VT chain from 1080p SDR `420v` to 1080p interpolated output.
- Determine whether Apple `VTOpticalFlowConfiguration` alone can pass the compute gate.
- Produce visual evidence focused on HUD text, motion background, and disocclusion.
- Preserve 60 Hz Low latency as the default safe path and keep its tail diagnosis separate.

## Non-goals

- No scheduler rewrite.
- No App runtime integration.
- No fixed 1440p/4K upscaling.
- No quality claim from compute timing alone.
- No hand-written Metal pyramid optical flow until Apple flow proves insufficient or unusable.

## Constraints

- Hardware: this M2 Max, macOS 27 SDK.
- Fixtures: 30-frame PS5 `420v` clips from
  `.omp/research/restoration/restoration-b/task4-heldout/fixtures/`.
- Compute hard gate: isolated full-chain p95 `<= 5.0 ms`, with a `4–6 ms` runtime concurrency
  safety margin before any future App discussion.
- Visual hard stop: obvious HUD tearing/double image or unacceptable disocclusion ghosting in
  `scene4-motion` stops the route.
- Full chain must include 1080p `420v` GPU downsample, low-resolution flow, flow upsample,
  1080p warp, occlusion weighting, HUD/static gating, and 1080p output write.
- Apple flow source format is `RGhA` (`kCVPixelFormatType_64RGBAHalf`); flow output is
  `2C0h` (`kCVPixelFormatType_TwoComponent16Half`) at a reduced grid. Binding and conversion cost
  must be included.

## Approaches

1. **Apple flow first**: GPU-convert/downsample `420v` luma to `RGhA`, run
   `VTOpticalFlowConfiguration` at `480×270`, `640×360`, `960×540`, quality and normal priority,
   upsample `2C0h` flow, warp 1080p, apply occlusion/HUD protection. Recommended first because it
   can disqualify or validate the cheapest path before writing a custom pyramid matcher.
2. **Hand-written Metal 3-level pyramid**: only if Apple flow misses the compute gate or its flow
   grid/format conversion is too costly. Use luma-only coarse-to-fine block matching with Census
   or mean-normalized SAD and output forward/backward fields. Higher implementation cost but
   controllable.
3. **Route 1 only**: accepted fallback if either route 2 gate fails. Already has a fast safe base
   (`decoded→presented p50 2.84 ms`).

## Parts

- `.omp/tools/route2-flow-warp-compute.swift`: Apple-flow full-chain timing CLI.
- `.omp/tools/route2-flow-warp-visual.swift` or Python helper: exports comparison frames.
- `.omp/report/frame-generation/route2-lowres-flow-warp.md`: compute and visual evidence.
- `.omp/tools/low_latency_tail_analysis.py`: route 1 tail diagnosis from existing JSONL.

## What is left to the builder

- Add a tiny focused contract test for each CLI's JSON/output contract.
- Run Apple flow first; only implement hand-written Metal pyramid if it fails.
- Keep all outputs under `.omp/report/frame-generation/` or `/tmp`; never in `Sources/`.

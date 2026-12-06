# Plan: Isolated VT LLFI cost probe

Date: 2026-12-04 · Status: completed · Branch: `develop`

## Objective

Measure why the in-app `VTLowLatencyFrameInterpolationConfiguration` call costs about 20 ms at
1080p SDR. Use an App-independent Swift CLI and real 30-frame PS5 `420v` fixtures. Do not change
`Renderer`, `FrameInterpolator`, queue policy, or presentation architecture.

## Affected files

- `.omp/tools/vt-llfi-probe.swift`: new standalone Swift CLI, compiled with `swiftc`.
- `.omp/tools/vt-llfi-probe-test.py`: new contract test for the CLI JSON output and invariants.
- `.omp/report/archive/frame-generation/vt-llfi-isolated-probe.md`: measured results and decision branch.
- `.omp/plans/vt-llfi-isolated-probe.md`: this plan.
- `memory-bank/state/activeContext.md`, `memory-bank/state/progress.md`: status updates after measurement.

## Implementation steps

1. Print `VTLowLatencyFrameInterpolationConfiguration` source/destination attributes for 1080p
   and 720p; resolve them with `CVPixelBufferCreateResolvedAttributesDictionary`.
2. Load the four 30-frame raw `420v` fixture clips. Treat the legacy `420f` metadata label as a
   metadata bug; raw bytes are limited-range 8-bit video luma/chroma.
3. Allocate IOSurface-backed pools with strict resolved attributes and pre-fill source frames.
   Add a decoder-like 420v pool variant for source-buffer compatibility comparison.
4. Implement two process variants: `process(parameters:completionHandler:)` and
   `process(with: MTLCommandBuffer, parameters:)`. Serialize one in-flight request per timing
   sample. Warmup 20 frames, then 300 timed frames.
5. Emit JSON with config attributes, pool attributes, attachment comparison, API mode, source
   mode, resolution, p50/p95/p99/max, dropped/errors, and per-frame timings on request.
6. Contract-test the CLI's JSON fields, zero errors, positive timings, and resolution scaling.
7. Run 1080p and 720p, both API modes, and both source modes. Write the report and choose branch A
   (call/buffer issue) or branch B (Apple LLFI compute floor).

## Dependencies

- macOS 27 SDK with `VTFrameProcessor` low-latency interpolation support.
- Existing fixtures under `.omp/research/restoration/restoration-b/task4-heldout/fixtures/`.
- `swiftc`; no SwiftPM target changes and no public source changes.

## Success criteria

- CLI runs without modifying App code.
- Every run reports zero processing errors and 300 timed frames after warmup.
- Source and destination buffers match resolved config attributes; mismatches are reported, not hidden.
- p50/p95 are available for both process APIs, both source modes, and 1080p/720p.
- Report states whether the measured floor is below 8.33 ms, below 12 ms, or above both.
- Boundary and diff checks pass; no commit is made without explicit authorization.

## Result

All 1080p variants cluster at `14.1–14.3 ms` p50 and `14.6–15.1 ms` p95. Raw/resolved
attributes, decoder-like buffers, a copy path, completion handler, Metal command buffer, and
dispatch QoS do not explain the App's `19.70/24.08 ms`. 720p is about `3.9 ms`, so the cost scales
superlinearly with resolution. Ruling: branch B with partial mitigation; Apple's 1080p LLFI floor
is above the 12 ms hard line. Do not rewrite scheduler queues. Report:
`.omp/report/archive/frame-generation/vt-llfi-isolated-probe.md`.

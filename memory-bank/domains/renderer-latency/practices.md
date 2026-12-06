# Renderer Latency · Practices

## Measurement protocol

1. Record build, mode, refresh rate, source frame rate, and display path.
2. State the timestamp pair used.
3. Collect enough samples to distinguish one-frame steps from noise.
4. Keep raw data in `.omp/report/archive/` and conclusions here.
5. State disproof conditions.

## Evidence grading

Use official platform docs and source first, then independent measurement, then local probes, then inference. Never
promote a lower grade above a higher one without explanation.

## Code review

Review `Renderer.swift` gates and `FrameGenerationPlan.swift` queue semantics together. A change in one without the
other is incomplete.

## SDR upsampler precision

- EASU output stays `.rgba16Float` until RCAS finishes; early 8-bit quantization brings banding back.
- RCAS writing `.bgra8Unorm` must apply `finalDither(pos) * (0.5 / 255.0)` like the EWA final pass.
- Keep HUD `GPU` p95 and stage0 per-frame `gpu` p95 separate; they answer different questions.

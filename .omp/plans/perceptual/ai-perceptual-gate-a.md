# Plan: AI perceptual Gate A and 1x weight search

Date: 2026-12-04 · Status: completed

## Objective

Measure the real M2 Max compute boundary for a 1080p 1x perceptual enhancer and find only photoreal /
game-oriented 1x weights that can inform Gate B. Do not add runtime code, do not train, and do not
commit.

## Approved scope

- Full `1920x1080 -> 1920x1080` graph timing, not only the earlier `960x540` convolution core.
- Include colour handling, `PixelUnshuffle(2)`, residual body, `PixelShuffle(2)`, strength residual
  blend, and local high-contrast HUD/text attenuation mask mix.
- Candidate ladder: `5x24`, `6x24`, `6x32`, `8x32`; `8x48` is ceiling-only.
- Compare MPSGraph GPU and Core ML. Log native `MLComputePlan` operator placement.
- Use `IOSurface`-backed `CVPixelBuffer` (`64RGBAHalf` or equivalent) for Core ML timing; no NumPy /
  `MLMultiArray` per-frame copies in the measured loop.
- 300 steady frames after warmup; report p50/p95, peak memory, first-50 vs last-50 drift, copies,
  and frame-budget impact with Classic and presentReady.
- Weight search: only `scale = 1`, photoreal/video/photo-deblur/decompression/3D-game domain,
  Compact / SPAN / Real-ESRGAN x1. Exclude anime/illustration weights.

## Affected files

- `.omp/plans/perceptual/ai-perceptual-gate-a.md` — this plan.
- `.omp/tools/restoration-b-ai/` — offline benchmark scripts and generated model artifacts.
- `.omp/research/perceptual/ai-perceptual-gate-a/gate-a/` — reports, manifests, raw results.
- `memory-bank/state/activeContext.md`, `memory-bank/state/progress.md` — outcome updates.

## Dependencies

- Isolated `/tmp/restoration-b-venv` with PyTorch, coremltools, numpy.
- Xcode SDK frameworks: Metal, MetalPerformanceShadersGraph, CoreML.
- Network for package install and weight search.

## Steps

1. Create isolated venv and record exact versions.
2. Run targeted weight search and classify runtime candidates vs ceiling-only.
3. Write full-graph MPSGraph benchmark and run all ladder configurations.
4. Export representative Core ML models, compile to `.mlmodelc`, log `MLComputePlan`, and run
   CVPixelBuffer-based 300-frame timing.
5. Add Classic/presentReady baseline accounting and verify no implicit frame-budget overrun.
6. Write `gate-a-compute.md` and `weight-manifest.md`; update memory; run boundary checks.

## Success criteria

- Every reported timing uses the full 1080p graph and states backend/compute plan.
- p50 <= 6 ms and p95 <= 8 ms for at least one runtime candidate, or a clear negative result.
- MLComputePlan records actual ANE/GPU/CPU placement for PixelUnshuffle/Shuffle and body layers.
- Weight manifest contains only 1x photoreal/game candidates with source/licence/domain; anime weights
  are explicitly excluded.
- No runtime app code changed; no commit made.

## Non-goals

- No LPIPS/PatchGAN training.
- No app/Renderer/Settings changes.

## Outcome

Gate A complete: MPSGraph full-graph p50/p95 passes at 5x24 and 6x24; Core ML fails every row.
GameSmooth 24x8 is the only clean runtime-shape photoreal/game weight, but it misses strict p50 by
0.562 ms and its anti-alias domain does not match TAA/compressed PS5 sources. No runtime exception,
training, or app code was accepted. Canonical archive:
`.omp/report/perceptual/gate-a-step1.md`.

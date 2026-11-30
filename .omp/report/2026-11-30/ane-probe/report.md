# CuNNy-4x16 Core ML ANE Probe

- Date: 2026-11-30
- App baseline: `d25cda2`
- App source: **unchanged**
- Probe: standalone Core ML model and Swift inference harness
- Input: `~/Movies/PS5Enhancement/sdr/frame-000.yuv`, 1920×1080 NV12, Rec.709
- Output: 3840×2160 RGB

## Model

Weights: `funnyplanter/CuNNy` `pretrained/4x16-NVL.pickle` (LGPL-3.0).

Architecture reproduced from the pickle:

- input 1×3×1080×1920 float16;
- `cin`: 3→16, 3×3, ReLU;
- four convolutions: 16→16, 3×3, ReLU;
- `cout`: 16→12, 3×3;
- depth-to-space 2×2 → 3×2160×3840 residual;
- bilinear 2× upscale of input;
- residual + bilinear → output 1×3×2160×3840.

Built with `coremltools` 9.0 and saved as a version-7 `.mlmodel`, then compiled with:

```sh
xcrun coremlcompiler compile /tmp/ane-probe/CuNNy4x16.mlmodel /tmp/ane-probe
```

The compiled `CuNNy4x16.mlmodelc` was accepted by Core ML. The model is a fixed-shape 1080p→4K graph; no tiling or dynamic shape was added.

## Timings

Five predictions after two warm-ups, same frame:

| `MLModelConfiguration.computeUnits` | Median | Min / Max |
|---|---:|---:|
| `.cpuAndNeuralEngine` | **16.45 ms** | 16.38 / 18.86 ms |
| `.all` | 16.45 ms | 16.28 / 18.10 ms |
| `.cpuAndGPU` | **14.70 ms** | 14.08 / 14.75 ms |
| `.cpuOnly` | 130.0 ms | 129.65 / 138.64 ms |

The `.cpuAndNeuralEngine` result is far above the `4 ms` probe gate. Core ML's `computeUnits` is a request, not a proof of ANE placement; the GPU arm being faster and the ANE arm not showing a distinct fast path means this graph does not demonstrate a viable ANE path at 4K. Either way, the measured latency fails.

## 400% comparison

- `ane-400.png`: CuNNy output crop.
- `bilinear-400.png`: bilinear 1080p→4K crop.
- `compare-400.png`: left ANE / right bilinear.

These are inference artifacts only. They do not certify Chinese glyph quality; the timing already fails the gate, so no app integration was attempted.

## Decision

Do not integrate Core ML. Keep `d25cda2` as the stable shader baseline. The next meaningful quality step would require a different input source (native 4K capture), not another 1080p shader or this 4K Core ML graph.

## Reproducibility

- `build_model.py`: pickle → Core ML model builder.
- `probe.swift`: NV12 reader, float16 multi-array fill, Core ML prediction, timing and PNG writer.
- `build.log`: coremltools save output.

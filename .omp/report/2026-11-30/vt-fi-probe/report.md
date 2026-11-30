# VTLowLatencyFrameInterpolation Phase 0 Probe

- Date: 2026-11-30
- App baseline: `d25cda2`
- Main app source: **unchanged**
- Probe input: `~/Movies/PS5Enhancement/sdr/frame-000.yuv`, `frame-001.yuv`
- Input format: 1920×1080 NV12 (`420v`), 8-bit
- Tested on: M2 Max, macOS 27.2

## API capability

```text
VTLowLatencyFrameInterpolationConfiguration.isSupported = true
frameWidth/frameHeight = 1920 / 1080
numberOfInterpolatedFrames = 1
spatialScaleFactor = 1
supportedPixelFormats = [875704438]  // 8-bit 420v only
maximumDimension(1) = 1920
maximumPixelCount(1) = 2,073,600
maximumDimension(2) = 640
maximumPixelCount(2) = 230,400
```

The temporal-only configuration accepts exactly 1920×1080. The 2× spatial
configuration is limited to 640×360-class input and is not usable for
1080p→4K. No 10-bit format was exposed by this configuration.

## Latency

Three warm-ups, 30 measured calls, same two frames:

| Path | Median | P95 | Min / Max |
|---|---:|---:|---:|
| async `process(parameters:)` | **13.75 ms** | 13.94 ms | 13.55 / 13.98 ms |
| Metal `process(with:parameters:)` | **13.82 ms** | 13.99 ms | 13.64 / 14.02 ms |

The Phase 0 gate was `≤ 4.0 ms`; both paths fail by more than 3×. The cost is
already above one 120 Hz frame period (8.33 ms), so even before `Clear 4K` it
cannot fit the 60→120 output schedule.

## Comparison

`compare-400.png`: left previous frame, center interpolation at phase 0.5,
right current frame, each cropped at 400% from the same region.

The output frame was written as raw NV12 and converted for inspection. This is
a latency/API probe, not an app integration; no UI text quality certification
is claimed.

## Decision

Do not enter Phase 1. Keep `d25cda2` as the final Remote Play baseline. The
tested VideoToolbox low-latency frame interpolation path cannot meet the
4 ms probe gate on 1080p.

Artifacts:

- `probe.swift`: capability, NV12 buffer construction, async and Metal timing
- `inspect.swift`: API capability printout
- `prev.png`, `fi.png`, `next.png`: full frames
- `prev-crop.png`, `fi-crop.png`, `next-crop.png`: 400% crops
- `compare-400.png`: three-panel comparison

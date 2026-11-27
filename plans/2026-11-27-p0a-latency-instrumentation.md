# Plan: P0a latency instrumentation

Date: 2026-11-27 · Status: completed

## Objective

Measure the current remote-play pipeline before changing it. The question is not "is the code fast?" but "where does a decoded frame wait, and does the 12 ms GPU block cross a VSync?" No render architecture, queue depth, drawable count, `framebufferOnly`, or output-size behavior changes in this phase.

## Timestamp schema

Per displayed frame, from the decoder callback to the display:

| Stage | Start | End | What it answers |
|---|---|---|---|
| decode | `VTDecompressionSessionDecodeFrame` entry | decoder callback entry | decoder cost, already tracked as `lastDecodeMs` |
| cadence | callback entry | after `FrameCadence.observe` | whether the per-frame CPU luma sample sits on the critical path |
| queue | after cadence | DisplayLink tick dequeues the frame | queue wait, the suspected VSync cost |
| drawable | tick entry | `nextDrawable()` returns | drawable/back-pressure cost |
| encode | drawable return | `cb.commit()` | CPU encoding cost |
| GPU | commit | command-buffer completed | GPU total, already tracked |
| present | GPU complete | `drawable.presentedTime` | compositor/display delay |

GPU sub-stages use `MTLSharedEvent` signals at command-buffer boundaries, because on this M2 Max `MTLCounterSampleBuffer` sampling is not supported on compute/blit encoders:

- signal 0: command-buffer start
- signal 1: after FSRCNNX + Lanczos (or after the first render when no neural path)
- signal 2: after render, MetalFX/bilinear/Lanczos, CAS, grade, look, compare, overlay, recorder
- signal 3: after final blit (now the final full-screen render pass into the drawable)

The listener timestamps are host times, not GPU clock timestamps; they are for relative pass attribution only (±0.2 ms observed on a trivial queue), not a replacement for a Metal System Trace capture.

## Files

- `Sources/PS5Stream/Renderer.swift`: `QueuedFrame` carries decode/cadence timestamps; `tick` records tick/drawable/submit/present; trace aggregation and one-second line; optional shared-event signals.
- `Sources/PS5Stream/HEVCDecoder.swift`: pass the decoder callback time to `onFrame`.
- `Sources/PS5Stream/main.swift`: `--trace-latency` option and wiring; update usage line.
- `docs/learnings/2026-11-27-apple-frame-generation-latency.md`: measured results after the run.

## Acceptance

1. `swift build -c release` passes.
2. With `--trace-latency --interpolate off`, the log line adds p50/p95 for:
   `decode→cadence`, `cadence→tick`, `tick→drawable`, `drawable→submit`, `submit→gpu`, `gpu→present`, `decode→present`.
3. The same line adds GPU pass p50: `neural`, `lanczos`, `post`, `blit` (final present is a render pass, so `blit` is 0), plus total.
4. With `MTL_HUD_ENABLED=1`, record `Direct`/`Composited` and Present Delay: observed `Composited`, no Present Delay.
5. No behavior change when `--trace-latency` is absent.
- The PS5 must be streaming for live numbers; a file source exercises the same render code but excludes network/decode.

## Results

- Motion Off, native fullscreen, file source: `1920x1080 -> 4112x2312`, HUD `Composited`, 59–60 shown, GPU 12.6–13.1 ms, `cb-gpu` p50 13.0–13.4, `dec-pres` p50 39.7–39.9, no Present Delay. The old `dec-pres 3.37` is **not explained** by the completion-callback/presentedTime mismatch: `decodeAt` is at the start, and the old trace never printed a minimum. It remains an unidentified old sample; the current anomaly guard saw zero in 112 samples, which is not proof of a physical cause.
- Final present pass is legal with `framebufferOnly=true`. Native fullscreen still yields a 2056×1290 content area on this notched display, so the drawable is `4112×2580` and WindowServer reports `Composited`. The ~0.5–1 ms gap in the app's GPU sum is encoder/setup/sync inside the same command buffer; WindowServer composite time is outside `cb.gpuEndTime - cb.gpuStartTime`.
- Borderless 2056×1329 produced `4112×2658` but still `Composited`. A separately compiled minimal `.bgra8Unorm` Metal app was also `Composited` at 2580, but that is not a native-game control and does not prove a global block. The direct-window code was removed; do not claim Direct is impossible without the external control.
- Output targets after the content-resolution change: Native is the 1080p stream itself (`1920×1080`, no network, GPU 0.8–1.8 ms); 1440p is one Lanczos pass to `2560×1440` (GPU 2.4–3.0 ms); 2160p is `3840×2160` with Neural HQ (GPU 30–31 ms, 44–46 shown), Neural fast (6.1–8.0 ms, 59–60 shown) or MetalFX (2.8–3.0 ms, 57–59 shown). The earlier 2160p 11.8 ms number was not reproduced and is not used.
- Trace mode adds four `MTLSharedEvent` signals per frame; use `--trace-latency` for measurement only. Trace-off behavior is unchanged apart from the final render pass and output-target plumbing.

## Decision

Keep the final render pass and `framebufferOnly=true`; Direct remains unproven. P0b (same-queue pre-render) is deferred on ROI, not because a 120 Hz baseline is a prerequisite: at 12.6 ms single-frame GPU and no Direct, its expected gain is about 3–4 ms, and it costs two 152 MB slots plus event and recording complexity. Prioritize lowering GPU time first. Manual 1440p/2160p output is a product option, not a latency optimization; 4K Neural HQ is not usable at 30 ms.


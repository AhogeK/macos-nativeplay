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
- Borderless 2056×1329 produced `4112×2658` but still `Composited`. A clean native Metal control (borderless 2056×1329, 4112×2658 drawable, `.bgra8Unorm`, clear-only, no overlay or native subviews) also showed `Composited`, 120 fps, GPU 0.05 ms, Frame Interval 8.33 ms, no Present Delay. This is the external app control, not a game, but it makes a PS5Stream-specific cause unlikely in this desktop environment.
- Output targets after the content-resolution change: Native is the 1080p stream itself (`1920×1080`, no network, GPU 0.8–2.0 ms); 1440p is one Lanczos pass to `2560×1440` (GPU 2.4–3.0 ms); 2160p is `3840×2160` with Neural HQ (GPU 12.0–13.1 ms on a clean run), Neural fast (6.2–6.6 ms, 55–60 shown) or MetalFX (4.1–4.6 ms, 60 shown). The earlier 2160p 30 ms HQ result was an old-process/contended run, not a code regression; the earlier 11.8 ms number was from a different measurement and is not used.
- Motion Off real-stream clean baselines: Native `dec-pres` p50 26–31 ms; MetalFX 4K 28–31 ms; Neural fast 4K 29–30 ms; Neural HQ 4K 27–30 ms. HUD is `Composited` with no Present Delay; `sub-pres` stays ~24.8 ms in all modes, so GPU cost below ~8 ms does not move end-to-end latency while the app remains composited. Trace mode adds four `MTLSharedEvent` signals per frame; use `--trace-latency` for measurement only.
- `CAMetalDisplayLink` with three drawables and `preferredFrameLatency` 1–3 replaced `CADisplayLink`. It cuts `cad-tick` from ~5.6 ms to ~1.1 ms, but `sub-pres` remains ~24.8 ms and 1 vs 2 makes no measurable difference. The control is exposed as Settings → Present and `--frame-latency`; keep it for the tighter callback, not as a latency win.

## Decision
Keep the final render pass and `framebufferOnly=true`; the `CAMetalDisplayLink` path stays for its tighter tick, but it does not bypass the compositor. Direct is not worth chasing further in this setup: a clean native Metal control at 2658 stays `Composited`, so the remaining ~10 ms present path is WindowServer/compositor cost, not PS5Stream configuration. P0b (same-queue pre-render) is deferred on ROI, not because a 120 Hz baseline is a prerequisite: at 12–13 ms single-frame HQ or 4–6 ms MetalFX with no Direct, its expected gain is about 3–4 ms, and it costs two 152 MB slots plus event and recording complexity. Prioritize lowering GPU cost. Manual 1440p/2160p output is a product option, not a latency optimization; 4K Neural HQ has no headroom despite its clean ~12 ms result.

## Veyra mapping

- Adopt Veyra's lifetime rule: one decoder-owned source image per frame, one render submission, one present; never borrow a slot still owned by the GPU. `CAMetalDisplayLink` now supplies the drawable and target timestamp directly, and the three-drawable cap is explicit.
- Keep the mailbox shallow and prefer the newest complete frame over queued old frames. Do not add a present thread or a look-ahead buffer: the measured commit path is already ~0.2 ms, while `sub-pres` is ~24.8 ms.
- Report three layers separately, as Veyra does: capture/decode ingress (`decodeAt`), GPU graph (`cb.gpuStart/gpuEnd`), and present (`drawable.presentedTime`). Do not present their sum as end-to-end latency.
- External native-app control done: a clean borderless `.bgra8Unorm` clear-only app at 4112×2658 still showed `Composited` (120 fps, GPU 0.05 ms, Frame Interval 8.33 ms). A native fullscreen game is the only remaining control, but this is enough to stop chasing Direct for this setup. The Content badge remains native; hide it for any future Direct test. No Metal-rendered badge or further 4K-specific pipeline is required.
- Next order: (1) lower the 4K GPU path; (2) decide whether 1440p is needed on external 1440p displays; (3) only then decide on P0b pre-render. Do not spend more on Direct unless a native fullscreen game shows `Direct` on this machine.

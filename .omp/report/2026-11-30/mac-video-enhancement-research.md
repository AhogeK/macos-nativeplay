# Mac 端 1080p60 HDR10 画质增强技术地基（Stage 0 研究）

Date: 2026-11-30 · Status: research complete, implementation not started
Target: `PS5Stream` on Apple M2 Max, macOS 27.2, 1080p60, SDR + HDR10 (Rec.2020/PQ), output 4112×2313 effective area.

## 0. Coverage

Coverage: standard tier, 4 sub-questions, 6 resource classes, 27 sources actually opened (official Apple docs/videos, local SDK headers + local source, GitHub repositories/code, papers, community wiki/manual, own runtime probes). Floor met: ≥3 channels, ≥1 primary, ≥12 sources. No browser-only/JS-walled source was load-bearing; no paywalled source was used.

## 1. Scope

The ask: find the best Mac-native path to make the 1080p PS5 stream visibly sharper/denser without destroying the current low-latency pipeline (local low-latency mode measured ~3.7 ms total). This is not a request to port Veyra feature-for-feature; it is a request to establish which Apple APIs and which small models can actually run on this machine.

Assumptions:

- The current `Renderer` HDR path is the baseline: 10-bit `x420` → PQ-encoded `rgba16Float` → `CAMetalLayer` with `itur_2100_PQ` and HDR10 EDR metadata.
- The target display is the built-in XDR panel; the effective 16:9 area is 4112×2313, not the full 4112×2658.
- “Best” means: visible improvement at 400% crop over Catmull-Rom, added p95 latency ≤ 8 ms, no HUD/face ghosting, no HDR hue/tonality regression, and a feature flag that can be turned off.
- A local-only model is preferred over network/model-download paths.

The one fact that would change the conclusion: a Metal/Core ML detail network measured at ≤ 8 ms with a clear win over Catmull-Rom on real PS5 frames and stable PQ output. That would move the small-CNN route from “probe first” to “primary path”.

## 2. Answer

**Confidence: medium-high on API limits and latency; low on visual ranking.** The API/latency claims below are runtime observations on this machine. No 400% visual A/B was run in this study, so no claim is made that any candidate “looks better” yet.

**There is no drop-in DLSS5-class path on macOS.** The defensible best plan is a gated hybrid, in this order:

1. **Stage 0 probe first, not a Renderer rewrite.** Use an isolated CLI to compare Catmull-Rom, MetalFX Spatial, VideoToolbox low-latency SR (SDR tiled), and a small Metal CNN. The first two are ready today; the CNN is the only route with a credible chance of adding detail rather than only sharpening edges.
2. **MetalFX Spatial is the cheapest HDR-capable candidate**: 0.75–1.23 ms median GPU time for 1080p→4112×2313 on M2 Max, and `.rgba16Float` + `.hdr` creates successfully. It is still a spatial filter; it cannot invent detail, and the Mac community implementation reports it sharpens grain/dither. Treat it as a candidate to measure, not a proven quality win.
3. **VideoToolbox low-latency SR cannot be the 1080p HDR path.** Runtime probe: maximum source size 1280×1280; 1920×1080 is unsupported; the only accepted pixel format is 8-bit `420v`; at 960×540→1920×1080 it costs ~2.0–3.5 ms per frame. A tiled SDR path is possible (2–4 tiles plus composition), but it is 8-bit only. The 10-bit high-quality `VTSuperResolutionScaler` is 4× only and measured ~134 ms/frame at 960×540→3840×2160, with an 8.1 s first session; it is not a 60 fps path.
4. **MetalFX Temporal is not a 2D-video drop-in.** Apple’s contract requires jittered color, motion vectors from current→previous, depth, and previous output. A 2D stream has none of these natively. `VTOpticalFlow` can supply motion, but not depth or a meaningful jitter sequence; fake depth + zero jitter is outside the intended contract and must be proven against ghosting/HUD smear before it is considered.
5. **The only credible “add detail” route is a small Metal CNN** (ArtCNN C4F32/C4F16, FSRCNNX, or a SPAN-class model converted to Metal/Core ML). This is not speculative: `meyra` already ships FSRCNNX 8-0-4-1 and ArtCNN C4F16 as Metal shader passes with `*.net` weights, and ArtCNN’s C4F32 is ~48k parameters, MIT-licensed, and explicitly aimed at real-time video. The open question is quality and HDR-safe integration, not whether a small CNN can run.
6. **Do not start with Veyra/DLSS5 NR.** Veyra is Windows 11 + DirectX 12, with GPU packages for NVIDIA/AMD (SF310.9.16, NVIDIA original, AMD HIP); its own community guide reports 1080p NR using about half a 5060 Ti and multiple layers being impractical at 60 fps. There is no public macOS weight set or Metal backend. The Mac counterpart `meyra` explicitly says it is not DLSS and “can’t add detail that isn’t in the picture”.

**Best current architecture decision:** keep Catmull-Rom as the always-available fallback; add `MTLFXSpatialScaler` behind a flag only if the probe shows a real win; invest the main effort in a luma-domain Metal CNN with a UI mask and HDR delta reconstruction; leave Temporal/NR behind a separate research gate.

## 3. Evidence

| Claim | Class | Source | Where | Date / channel |
|---|---|---|---|---|
| Low-latency VideoToolbox SR is supported on this M2 Max, but max source is 1280×1280; 1920×1080 has no supported scale factor; 960×540 supports 1.5×/2.0×. | primary + observation | macOS 27 SDK header + own probe | `VTFrameProcessor_LowLatencySuperResolutionScaler.h` (`maximumDimensions`, `maximumPixelCountForSpatialScaleFactor:`); probe output `lowLatencyMaxDimensions 1280 1280`, `lowLatencyScales 1920 1080 []` | 2026-11-30 · local SDK + `/tmp/ps5stream-api-probe` |
| Low-latency SR accepts only 8-bit `420v` (875704438), both source and destination. | primary + observation | SDK header + probe | `supportedPixelFormats` / `sourcePixelBufferAttributes`; probe `lowLatencyConfig ok [875704438]` | 2026-11-30 · local |
| Low-latency SR 960×540→1920×1080 costs ~2.0–3.5 ms per frame; session start 21–46 ms (warm/cached). | benchmark | own probe | 8 blank 420v frames; `vtsr_ms [1.76…5.11]`, median 1.97 and 3.54 in two runs; `session_start_ms` 21.3/46.5 | 2026-11-30 · `/tmp/ps5stream-vtsr-bench` |
| High-quality `VTSuperResolutionScaler` exposes only scale factor 4, accepts 10-bit `x420`, and is model-ready; 960×540→3840×2160 costs ~134 ms/frame; first session 8.1 s. | primary + benchmark | SDK header + own probe | probe `superResolutionSupportedScales [4]`, `model_status 2`, `superResolutionDest 960 540 3840×2160`; `vtsr4_median 133.7/133.8`, `session_start_ms 8133` | 2026-11-30 · local |
| MetalFX Spatial supports `rgba16Float` input/output in `.hdr`, `.linear`, and `.perceptual`; 1080p→4112×2313 measured 0.75–1.23 ms median. | primary + benchmark | `MTLFXSpatialScaler.h` + own probe | header `MTLFXSpatialScalerColorProcessingMode`; probe `spatial-rgba16f-hdr true`; benchmark medians 0.748/1.231 HDR, 0.734/0.829 perceptual, 1.067/0.748 linear | 2026-11-30 · local |
| MetalFX Spatial `.hdr` performs a reversible tone-mapping operation; do not assume it accepts raw PQ code values unchanged. | primary | Apple SDK header | `MTLFXSpatialScalerColorProcessingModeHDR`: “MetalFX performs a reversible tone mapping operation to convert your data to the `[0,1]` range” | 2026-11-30 · official SDK |
| MetalFX Temporal requires jittered color, motion vectors, and depth; it is designed for 3D render pipelines, not decoded 2D video. | primary | Apple WWDC22 + SDK | WWDC22 10103 transcript: “Temporal AA and upscaling also requires a color input that is jittered, as well as motion and depth data”; `MTLFXTemporalScaler.h` motion/depth/reactive inputs | 2022 session, current API · Apple |
| Temporal scaler supports `rgba16Float` and scale range 1.0–3.0, but exposes no `colorProcessingMode`; only the spatial scaler has explicit HDR/linear/perceptual modes. | primary | SDK headers + probe | `MTLFXTemporalScaler.h`; `rg` across MetalFX headers finds `colorProcessingMode` only in `MTLFXSpatialScaler.h`; probe `temporalScaleRange 1.0 3.0`, `temporal-rgba16f true` | 2026-11-30 · local |
| Apple’s low-latency SR is intended for real-time receiving, but its ML model load can take longer than a frame; the API docs warn not to block UI/render. | primary | Apple WWDC25 + API docs | WWDC25 300: low-latency SR for real-time; API doc `VTLowLatency...`: “ML model loading may take longer than a frame time” | 2025/2026 · Apple |
| `meyra` (Mac counterpart) uses MetalFX, Apple low-latency SR, FSRCNNX/ArtCNN shader nets, dither removal, luma sharpening; Apple SR is limited to ~1280 px/side, splits 1080p into overlapping halves, is softer, and costs ~9 ms more than MetalFX; MetalFX is sharpest but sharpens grain/dither. | secondary (author’s manual) + primary code | `k33bs/meyra` README/MANUAL/code | MANUAL §“upscaling” lines ~418–424; `src/nets.mm`, `resources/Shaders.metal`, `resources/nets/1-fsrcnnx-8-0-4-1.net`, `2-artcnn-c4f16.net` | repo current to 2026-11 · GitHub |
| `meyra` ships real Metal CNN passes: FSRCNNX 8-0-4-1 and ArtCNN C4F16 as `*.net`, with half-precision option and pipeline caching. | primary (code) | `k33bs/meyra` source | `src/nets.mm` (`enhance: %s ready, %zu passes`), `resources/Shaders.metal` (`fsTiles`, `fsDown`, `fsHold`), net files | 2026-11 · GitHub |
| Veyra’s NR is Windows/DX12 and GPU-package-specific; community docs report 1080p NR ≈ half a 5060 Ti, 1440p near saturation, 3 layers only at 30 fps, 1 layer at 60 fps, and NR-before-upscale ordering. | secondary (community wiki) | Veyra wiki + README | Wiki Guide 02 §2–3; README “Windows 11 x64 and DirectX 12 required”, GPU packages SF310.9.16/NVIDIA original/AMD HIP | snapshot 2026-11-05 · GitHub |
| ArtCNN C4F32 is ~48k parameters, MIT, GLSL/ONNX, explicitly for real-time video; ArtCNN R models are non-real-time quality models. | primary (repo) | `Artoriuz/ArtCNN` | README model table: C4F32 ~48k, “real-time tasks if hardware allows”; R16F96 ~4M | 2024 · GitHub |
| SPAN is an efficient SISR network (CVPR-W NTIRE 2024 winner), but its official implementation is PyTorch/BasicSR/CUDA; it is single-image SR and has no built-in temporal consistency. | primary | SPAN paper + repo | arXiv 2311.12770 abstract/method; repo README install (`pytorch`, `cuda`), no Core ML/Metal backend | 2023–2024 · paper/code |
| Real-ESRGAN is a blind real-world SR GAN; it is a quality reference, not a real-time video path, and generative detail can be invented. | primary | Real-ESRGAN paper | arXiv 2107.10833 abstract/introduction: high-order degradation, U-Net discriminator, real-world restoration | 2021 · paper |
| Current `PS5Stream` pipeline is exactly one YCbCr→PQ RGBA16F pass plus one Catmull-Rom scale into the ready texture; no enhancement stage exists. | primary (local code) | `Sources/PS5Stream/Renderer.swift` | `preRender` lines ~885–1030: Pass 1 `presentTexture`, Pass 2 `presentPipeline`; `configureEDR` lines ~510–522 sets `itur_2100_PQ` and HDR10 metadata | 2026-11-30 · local repo |

### Source index

Apple / SDK:

- <https://developer.apple.com/documentation/videotoolbox/vtlowlatencysuperresolutionscalerconfiguration>
- <https://developer.apple.com/documentation/videotoolbox/vtsuperresolutionscalerconfiguration>
- <https://developer.apple.com/documentation/metalfx/mtlfxtemporalscaler>
- <https://developer.apple.com/documentation/metalfx/mtlfxspatialscalercolorprocessingmode/hdr>
- <https://developer.apple.com/videos/play/wwdc2025/300/>
- <https://developer.apple.com/videos/play/wwdc2022/10103/>
- <https://developer.apple.com/documentation/metalfx/applying-temporal-antialiasing-and-upscaling-using-metalfx>
- Local SDK: `$(xcrun --show-sdk-path)/System/Library/Frameworks/VideoToolbox.framework/Versions/A/Headers/VTFrameProcessor_LowLatencySuperResolutionScaler.h`, `VTFrameProcessor_SuperResolutionScaler.h`, `VTFrameProcessor_OpticalFlow.h`, `VTFrameProcessor.h`
- Local SDK: `.../MetalFX.framework/Versions/A/Headers/MTLFXSpatialScaler.h`, `MTLFXTemporalScaler.h`

Code / cases:

- <https://github.com/k33bs/meyra> (README, `MANUAL.md`, `src/nets.mm`, `resources/Shaders.metal`, `resources/nets/1-fsrcnnx-8-0-4-1.net`, `2-artcnn-c4f16.net`)
- <https://github.com/Likely7/Veyra-NRVideo>
- <https://github.com/Likely7/Veyra-NRVideo/wiki/Guide-02-Features-and-Settings>
- <https://github.com/hongyuanyu/SPAN>
- <https://github.com/Artoriuz/ArtCNN>

Papers:

- <https://arxiv.org/abs/2311.12770> (SPAN, v3 2024-05-12)
- <https://arxiv.org/abs/2107.10833> (Real-ESRGAN, 2021-08-17)

Local:

- `Sources/PS5Stream/Renderer.swift`
- `.omp/report/2026-11-30/mac-video-enhancement-probes.txt`

## 4. Contradictions and gaps

**Contradiction 1 — “low latency” vs 1080p/8-bit.** Apple markets `VTLowLatencySuperResolutionScaler` for real-time receiving, yet the runtime says 1080p is unsupported and only 8-bit `420v` is accepted. This is not a documentation error: the API’s maximum is 1280×1280, and `meyra` independently reports the same ~1280 px/side limit and a split-and-composite workaround. The name describes the algorithm’s latency, not unrestricted 1080p/HDR coverage. The workaround is tiling, not a larger input.

**Contradiction 2 — our per-tile latency vs meyra’s “+9 ms”.** Our 960×540→1080p tile measured 2.0–3.5 ms; meyra reports Apple SR costing ~9 ms more than MetalFX with frame generation. These are not the same measurement: meyra’s number includes its split, overlap, composite, and frame-generation interaction; ours is one blank tile and excludes composition. Do not quote either as the end-to-end cost until the Stage 0 probe measures the actual tile count, overlap, and present path.

**Contradiction 3 — “DLSS5 NR can be recreated on Mac” vs the artifact evidence.** The expert’s claim is a design hypothesis; the artifact evidence is Windows/DX12, vendor GPU packages, and no macOS weights/backend. `meyra` is the closest Mac counterpart and explicitly does not implement NR. Treat “NR on Mac” as unproven until someone publishes weights and a Metal/Core ML implementation, not as an engineering detail.

**Gap 1 — no 400% visual A/B.** Closing action: capture three 10 s clips (SDR, HDR10, high-motion grass/stone + HUD), run the four arms, export 400% crops and a 120-frame flicker/ghosting strip.

**Gap 2 — no HDR PQ color-accuracy test.** Closing action: test three feeds into MetalFX Spatial: (a) raw PQ code values + `.hdr`, (b) PQ→linear nits + `.hdr`, (c) tone-map to SDR + `.perceptual`. Measure 18% gray, 100/1000-nit patches, Rec.2020 primaries, and a face/grass crop. The current shader returns PQ code values in `[0,1]`; `.hdr` is documented as reversible tone mapping, so (a) is the highest-risk case.

**Gap 3 — no measured Metal/Core ML CNN on M2 Max.** Closing action: port ArtCNN C4F32 (and optionally SPAN-F) to a standalone Metal compute or Core ML probe; measure luma-only 1080p→2× at p50/p95 and compare 400% crops against Catmull-Rom and MetalFX Spatial.

**Gap 4 — no temporal/optical-flow probe.** Closing action: use `VTOpticalFlowConfiguration` for forward/backward flow, synthesize a constant depth texture and zero jitter, run `MTLFXTemporalScaler`; measure ghosting on a fast pan and a fixed HUD. This is an experiment, not a recommended product path.

**Gap 5 — low-latency SR tile seams and HDR.** Closing action: test 2-tile/4-tile layouts at 960×540 and 1280×720, measure seam visibility on a grid/HUD, and confirm there is no 10-bit input path (there is not).

**Gap 6 — Veyra source not inspected.** We read its README/wiki, not its C++ source; any claim about its internal NR math is out of scope. The only load-bearing facts used here are platform/dependency and community-reported cost.

## 5. Freshness audit

- Newest load-bearing: Apple macOS 27 SDK/API docs and WWDC25 (2025–2026); `meyra` repo (current to 2026-11); Veyra wiki snapshot 2026-11-05.
- Oldest load-bearing: Real-ESRGAN 2021 — used only as a quality/restoration reference, not as evidence of real-time performance; SPAN 2023–2024 — architecture/efficiency evidence; WWDC22 2022 — still the current MetalFX temporal contract and API.
- No newer Mac-specific benchmark replaces the meyra manual or our runtime probe. SPAN-F (2025) is a newer efficient variant, but not yet measured on this machine; do not treat it as a drop-in.
- No source cited here is deprecated for the APIs used; `VTLowLatencySuperResolutionScaler` is macOS 26+, `VTSuperResolutionScaler` is macOS 26+, MetalFX temporal is macOS 13+.

## 6. Alternatives and counter-case

| Option | Added cost / risk | What it can and cannot do | Verdict |
|---|---|---|---|
| Current Catmull-Rom | 0 ms (already in pipeline); no model | Sharp scale, no detail reconstruction; may ring less than Lanczos | Keep as fallback and baseline |
| MetalFX Spatial | ~0.7–1.2 ms measured; HDR mode exists; low integration risk | Spatial edge reconstruction; no temporal accumulation; may sharpen grain/dither; HDR color semantics must be validated | First probe; ship only if 400% win is clear |
| VideoToolbox low-latency SR | ~2–3.5 ms/tile + composition; 1280 limit; 8-bit only | Real ML SR; clean/soft character; no HDR10; tiling seams | SDR fallback / secondary arm; not the HDR solution |
| VideoToolbox high-quality SR | ~134 ms/frame; 8.1 s first session; 4× only; 8K output at 1080p | High-quality restoration; 10-bit capable | Reject for 60 fps live |
| Metal CNN (ArtCNN/FSRCNNX/SPAN) | Unknown; target 2–8 ms; port + HDR proxy + UI mask | The only route likely to add real detail; may hallucinate, flicker, or look plastic | Main research bet; must be measured |
| MetalFX Temporal + optical flow | Unknown; motion/depth contract mismatch; ghosting risk | Temporal accumulation can be best quality in 3D; in 2D it is an approximation | Research gate only |
| Veyra/DLSS5 NR port | Windows/DX12 + proprietary GPU packages; compute envelope far above M2 Max | Generative detail; high cost; no Mac weights | Reject for now |

**Counter-case to “just add MetalFX Spatial”:** the current Catmull-Rom is already sharp; MetalFX can amplify compression noise, dither, and grain (meyra explicitly warns this). A spatial-only change may make the image look “crunchier” without adding real detail. That is why the gate is a 400% A/B plus a 120-frame stability test, not a latency-only decision.

**Counter-case to “train/port a CNN”:** a small CNN can invent texture that was never in the stream, and can distort HUD text/faces. The design must include a feather-edged UI mask, a strength control, and a luma-only or PQ-delta path; otherwise the quality risk is larger than the gain.

## 7. Local facts

- Host/API: Apple M2 Max, macOS 27.2, Xcode macOS 27 SDK; MetalFX spatial/temporal both supported; `MTLCreateSystemDefaultDevice()` returns `Apple M2 Max`.
- Runtime API probe: source `.omp/report/2026-11-30/probes/ps5stream-api-probe.swift` (compiled to `/tmp/ps5stream-api-probe`). Results: low-latency SR max 1280×1280, 1080p unsupported, 960×540 scales [1.5, 2.0], format `[875704438]` (8-bit `420v`); high-quality SR scale [4], format `[1380411457]` (10-bit `x420`), model status 2 (ready), 1080p→7680×4320; optical flow supported, format `x420`; temporal scale 1.0–3.0.
- MetalFX spatial benchmark: source `.omp/report/2026-11-30/probes/ps5stream-spatial-bench.swift`; 30 frames, 1920×1080→4112×2313, GPU timestamps; HDR rgba16f median 0.748/1.231 ms, perceptual bgra8 0.734/0.829 ms, linear rgba16f 1.067/0.748 ms (two runs; GPU clock variance).
- Low-latency SR benchmark: source `.omp/report/2026-11-30/probes/ps5stream-vtsr-bench.swift`; 960×540→1920×1080, 8 blank 420v frames; medians 1.97/3.54 ms; session start 21.3/46.5 ms.
- High-quality SR benchmark: source `.omp/report/2026-11-30/probes/ps5stream-vtsr4-bench.swift`; 960×540→3840×2160, 5 frames; 129.9–162.0 ms plus one 1225.5 ms outlier; median 133.7/133.8 ms; session start 0.55/8.13 s.
- Evidence log saved at `.omp/report/2026-11-30/mac-video-enhancement-probes.txt`.
- Current code seam: `Sources/PS5Stream/Renderer.swift` `preRender` Pass 1 (YCbCr→PQ rgba16F) and Pass 2 (Catmull-Rom into `ReadyTexturePool` slot); `presentReady` copies to drawable. HDR metadata is set in `configureEDR` (`itur_2100_PQ`, HDR10 1000 nits).
- No repository code was changed by this research; only this report and the probe log were added.

## 8. Action

1. **Freeze the baseline and capture test media.** Three 10 s clips: SDR 1080p60, HDR10 1080p60, and a high-motion grass/stone/HUD clip. Check: each clip has 120 frames and a readable HUD/face/grass crop.
2. **Build the isolated Stage 0 probe (no `Renderer` changes).** Arms: Catmull-Rom baseline, MetalFX Spatial `.hdr`/`.linear`, VideoToolbox low-latency SR tiled SDR, and ArtCNN C4F32 Metal (luma-only). Optional: SPAN-F Core ML. Check: per-arm p50/p95 GPU/ANE time and 400% crops.
3. **Run the HDR color matrix before integrating Spatial.** Feed raw PQ, PQ→linear, and SDR-tone-mapped inputs; measure 18% gray, 100/1000-nit patches, and a face crop. Check: no hue shift, no clipped highlights, no double tone mapping.
4. **Apply the gate.** Ship only if added p95 ≤ 8 ms, 400% crop is visibly better than Catmull-Rom, 120-frame HUD/edge test has no ghosting/shimmer, and HDR patches stay within the agreed tolerance. If no arm passes, keep Catmull-Rom and stop.
5. **Integrate the winner behind a flag.** Add `PS5STREAM_UPSCALER=catmull|spatial|cnn` (or equivalent) at the `preRender` seam; keep the low-latency present path untouched; verify `swift test --filter FramePlanningTests` and a 60 s live run with both SDR and HDR.
6. **Defer temporal/NR.** Only after Step 2, run the `VTOpticalFlow` + fake-depth/jitter temporal probe. Do not spend implementation time on DLSS5 NR until a macOS weight set and a Metal/Core ML backend exist.

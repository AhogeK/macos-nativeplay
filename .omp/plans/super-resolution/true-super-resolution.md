# True Super-Resolution Research Plan

Date: 2026-12-02 · Status: proposed · Branch: `develop`

## Objective

Replace the current spatial resampler with a true super-resolution path only if it beats native
1080p on the same display, without regressing the restored 120 Hz frame-generation baseline.

## Current truth

The runtime does not use a neural super-resolution model:

- `README.md:36` — Clear shader converts YCbCr to RGB, then EWA Lanczos scales 1080p to 1440p/4K;
  RCAS is adjustable sharpening.
- `README.md:49-50` — pipeline is EWA Lanczos then RCAS.
- `README.md:229` — runtime uses EWA Lanczos and RCAS; `EnhancementProbe` neural upscaler is
  offline research tooling only.
- `Sources/RenderShaders/ClearShaderSource.swift:203` — fragment function is `ewaLanczos`.

Therefore "Clear 4K" is reconstruction plus sharpening, not detail recovery. A native 1080p
connection can look sharper because it does not introduce the scaler's softening/halo tradeoff.
This matches the user's observation; do not defend the current 4K label as super-resolution.

### Native SDR color defect

The Native path is not an honest baseline today. `clearfrag` returns linear RGB
(`Sources/RenderShaders/ClearShaderSource.swift:180-200`); Native writes that through
`copyPipelineFloat` (`Sources/PS5Stream/Renderer.swift:349-351`) and then
`copyPipeline`/`copyfrag` into the sRGB drawable (`:1507-1509`) without a linear→encoded
transfer. The 4K path uses `ewaLanczos` and applies the BT.1886 transfer LUT
(`Sources/RenderShaders/ClearShaderSource.swift:245-255`; `Renderer.swift:1416-1423`).

That mismatch explains the user's observation: Native crushes shadows; 4K "restores" them
because it encodes correctly, not because Lanczos recovers detail. Fix Native before judging
any upscaler.

### Chiaki baseline

Chiaki-ng defaults to `ewa_lanczos` (`vendor/chiaki-ng/gui/src/settings.cpp:133`) and also
offers `FSRCNNX8` / `FSRCNNX16` (`:1218-1235`; `qmlmainwindow.cpp:2440-2474`). The local
`Sources/EnhancementProbe/NeuralUpscaler.swift:1` already contains the FSRCNNX 8/16 networks,
but the runtime does not use them (`README.md:229`). Therefore the current Clear path is the
same default class as Chiaki, not evidence that it beats Chiaki's neural upscaler.

## Apple SR feasibility result

`VTLowLatencySuperResolutionScaler` is available (macOS 26, header
`VTFrameProcessor_LowLatencySuperResolutionScaler.h:34`), but its source limits exclude a
1080p input:

- header `:76-79` — `maximumDimensions` / `minimumDimensions`.
- header `:92-106` — per-scale maximum dimension and pixel count.
- probe artifact `.omp/report/super-resolution/sr-feasibility/probe.txt`:
  - supported: true
  - max source: 1280×1280
  - scale factors: 1.5, 2.0, 4.0
  - 1.5×: max dimension 1280, max pixels 1,638,400
  - 2.0×: max dimension 960, max pixels 921,600
  - 4.0×: max dimension 480, max pixels 230,400

1920×1080 has 2,073,600 pixels, so it exceeds the source limit for 1.5× as well as 2×. Apple's
low-latency SR cannot take the current 1080p source and produce 4K directly. It could only work
from a downscaled 720p/540p source, which would not be true 1080p→4K reconstruction.

| Candidate | True detail recovery | 1080p source | 4K output | Status |
|---|---|---|---|---|
| Native after transfer fix | No invented detail | Yes | Monitor scales | Required baseline |
| Current EWA Lanczos + RCAS | No | Yes | Yes | Same class as Chiaki default |
| Chiaki FSRCNNX8/16 | Learned 2x luma | Yes | 2x then display | Must-beat reference |
| Apple VTLowLatencySuperResolutionScaler | ML SR | No (1280×1280 max) | Via downscale | Rejected |
| MetalFX Spatial | Edge-aware, not learned detail | TBD | TBD | Low-latency fallback |
| Core ML 1080→4K SR | Yes, model-dependent | TBD | TBD | Primary research |

## Plan

### Phase 0 — correct the baseline, then compare with Chiaki

1. Fix Native SDR transfer before any SR comparison. Native must render the same shadow
   detail as the 4K path with a neutral ramp and real game text; this is a correctness fix,
   not an upscaler change.
2. Capture the same scene four ways at the same display:
   - Native 1080p after transfer fix;
   - current Clear 4K;
   - Chiaki default EWA Lanczos;
   - Chiaki FSRCNNX16 if its GUI can run it.
3. Use text, high-contrast edges, and slow camera motion; record build, mode, display, and
   whether the monitor or app did the scaling.
4. Acceptance is blind A/B against BOTH native and Chiaki FSRCNNX16; merely beating the
   current Clear shader is not enough.

### Phase 1 — candidate research and standalone probe

1. Read the Apple MetalFX spatial API and supported input/output constraints at the pinned SDK.
2. Select one **1080p→4K Core ML** model candidate with a licence that permits local use; record
   model identity, input format, weights, and expected compute.
3. Extend only `Sources/EnhancementProbe` or a standalone probe first; do not touch the runtime
   path. Measure:
   - output quality on text/edges/motion;
   - GPU/ANE time per 1080p frame;
   - memory and thermal behavior;
   - artifacts (halo, ringing, temporal instability).
4. Record artifacts under `.omp/report/super-resolution/sr-feasibility/`.

### Phase 2 — gate before integration

Integrate only if all are true:

- blind A/B beats native 1080p and Chiaki FSRCNNX16 on the same display;
- no green/flicker/ghosting on a real run;
- frame time stays within the chosen mode budget (60 Hz or 120 Hz, stated explicitly);
- fallback to native 1080p is automatic on model/session failure;
- the mode label says what it actually is: `Native`, `Lanczos 4K`, or `SR 4K`, not a generic
  "Clear 4K" claim.

### Phase 3 — mode architecture

- Keep the restored 120 Hz 1080p frame-generation path unchanged until SR is proven.
- Decide whether SR runs before or after frame generation only after measuring both:
  - SR then FG;
  - FG then SR.
- Do not combine SR and FG if the combined path misses its stated deadline.

## Immediate next experiment

First fix the Native SDR transfer and verify shadow detail against the 4K path. Then run the
Chiaki FSRCNNX16 reference comparison. Only after those two baselines are honest should a
standalone 1080p→4K SR probe begin. No runtime upscaler change yet.

## No-go

- Do not call the current EWA Lanczos path "super-resolution".
- Do not use Apple low-latency SR from a downscaled source and claim 1080p detail recovery.
- Do not add a new production mode before the blind A/B gate.
- Do not commit or push without current-turn authorization.

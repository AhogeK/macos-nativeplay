# HDR Read-Only Evidence Pass

Date: 2026-12-01 · Status: uncommitted · Goal: locate HDR font softness and R★ darkness without speculative tuning.

## Reverts performed

- Removed `pqNorm` and `delta * 0.43` from `Sources/RenderShaders/RenderShaderSource.swift`.
- Restored HDR and SDR to the same raw `[0, 1]` 5-tap RCAS path.
- Restored `ewaLanczos` antiring weight to `0.65` for both HDR and SDR.

Dynamic `CAEDRMetadata.maxLuminance` was left unchanged in this pass because the current request only asked for the `pqNorm` revert and read-only evidence.

## Local environment facts

- Built-in display: `Color LCD`, `Built-in Liquid Retina XDR Display`, `3456 x 2234 Retina`, main display, `Automatically Adjust Brightness: Yes`.
- Power: `Now drawing from 'AC Power'`, internal battery 80%, AC attached, not charging.
- `pmset -g custom`: Battery `powermode 0`, AC `powermode 2`; no `lowpowermode` entry was reported. Treat low-power mode as off on AC, but this does not identify the ColorSync preset by name.
- `system_profiler` did not expose the active ColorSync preset name; only the XDR display type. Please confirm whether it is `Apple XDR Display (P3-1600 nits)` or a reference mode.

## Requested source excerpt 1 — full `fitfrag`

```metal
fragment float4 fitfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                        constant FitUniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 base = src.sample(s, in.uv).rgb;
    float2 size = float2(src.get_width(), src.get_height());
    float2 t = 1.0 / size;
    float2 t2 = 2.0 / size;
    const float3 lumaW = RCAS_LUMA;
    float b = dot(src.sample(s, in.uv + float2(0.0, -t.y)).rgb, lumaW);
    float d = dot(src.sample(s, in.uv + float2(-t.x, 0.0)).rgb, lumaW);
    float e = dot(base, lumaW);
    float f = dot(src.sample(s, in.uv + float2(t.x, 0.0)).rgb, lumaW);
    float h = dot(src.sample(s, in.uv + float2(0.0, t.y)).rgb, lumaW);

    float3 outColor = base;
    if (u.sharpness > 0.001) {
        float mn1 = min(min(b, d), min(f, h));
        float mx1 = max(max(b, d), max(f, h));
        float hitMin = min(mn1, e) / max(4.0 * mx1, 0.0001);
        float denom = 4.0 * mn1 - 4.0;
        float hitMax = abs(denom) > 0.0001 ? (1.0 - max(mx1, e)) / denom : 0.0;
        float atten = exp2(-2.0 * (1.0 - clamp(u.sharpness, 0.0, 1.0)));
        float lobe = max(-0.1875, min(max(-hitMin, hitMax), 0.0)) * atten;
        float nz = 0.25 * b + 0.25 * d + 0.25 * f + 0.25 * h - e;
        nz = clamp(abs(nz) / max(mx1 - mn1, 0.0001), 0.0, 1.0);
        lobe *= (-0.5 * nz + 1.0);
        float sharp = (lobe * (b + d + f + h) + e) / (4.0 * lobe + 1.0);
        float delta = sharp - e;
        float b2 = dot(src.sample(s, in.uv + float2(0.0, -t2.y)).rgb, lumaW);
        float d2 = dot(src.sample(s, in.uv + float2(-t2.x, 0.0)).rgb, lumaW);
        float f2 = dot(src.sample(s, in.uv + float2(t2.x, 0.0)).rgb, lumaW);
        float h2 = dot(src.sample(s, in.uv + float2(0.0, t2.y)).rgb, lumaW);
        float mn2 = min(min(b2, d2), min(f2, h2));
        float mx2 = max(max(b2, d2), max(f2, h2));
        float hitMin2 = min(mn2, e) / max(4.0 * mx2, 0.0001);
        float denom2 = 4.0 * mn2 - 4.0;
        float hitMax2 = abs(denom2) > 0.0001 ? (1.0 - max(mx2, e)) / denom2 : 0.0;
        float lobe2 = max(-0.1875, min(max(-hitMin2, hitMax2), 0.0)) * atten;
        float nz2 = 0.25 * b2 + 0.25 * d2 + 0.25 * f2 + 0.25 * h2 - e;
        nz2 = clamp(abs(nz2) / max(mx2 - mn2, 0.0001), 0.0, 1.0);
        lobe2 *= (-0.5 * nz2 + 1.0);
        float sharp2 = (lobe2 * (b2 + d2 + f2 + h2) + e) / (4.0 * lobe2 + 1.0);
        float delta2 = sharp2 - e;
        delta += 0.25 * clamp(delta2, min(mn2, e) - e, max(mx2, e) - e);
        float endGate = smoothstep(0.0, 0.08, e) * (1.0 - smoothstep(0.92, 1.0, e));
        float outY = clamp(e + delta * endGate, min(mn1, e), max(mx1, e));
        outColor = base + (outY - e);
    }
    if (u.hdr > 0.5) {
        float3 pq = clamp(outColor, 0.0, 1.0);
        return float4(hdrPQToLinear(pq) * 100.0, 1.0);
    }
    outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
    return float4(outColor, 1.0);
}
```

## Requested source excerpt 2 — 10-bit x420 `u.scale` / `u.offset` / `u.m`

```swift
    private func describe(_ pb: CVPixelBuffer) -> FrameInfo? {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let full: Bool
        let tenBit: Bool
        switch fmt {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            full = false; tenBit = false
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            full = true; tenBit = false
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            full = false; tenBit = true
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            full = true; tenBit = true
        default:
            return nil
        }
        func attachment(_ key: CFString) -> String? {
            CVBufferCopyAttachment(pb, key, nil) as? String
        }
        let matrix = attachment(kCVImageBufferYCbCrMatrixKey)
        let transfer = attachment(kCVImageBufferTransferFunctionKey)
        let isPQ = transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        if isPQ != edrConfigured {
            edrConfigured = isPQ
            lock.lock()
            hdrActive = isPQ
            lock.unlock()
            configureEDR(isPQ)
        }
        let siting = attachment(kCVImageBufferChromaLocationTopFieldKey)
        // H.264/HEVC 4:2:0 is left-sited by default. The shader assumes centred siting, so a
        // Left-sited chroma places the 960-wide sample at the left luma column, so its
        // centre is a quarter chroma texel to the right of the luma sample.
        let chromaShift: Float = siting == (kCVImageBufferChromaLocation_Left as String) ? 0.25 : 0
        var is2020 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        if tenBit && isPQ && matrix == nil {
            Self.hdrWarningLock.lock()
            if !Self.warnedHDRMatrix {
                Self.warnedHDRMatrix = true
                print("render: warning: HDR frame has no YCbCrMatrix; assuming ITU_R_2020")
            }
            Self.hdrWarningLock.unlock()
            is2020 = true
        }
        let is601 = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
        let (kr, kb): (Float, Float) = is2020 ? (0.2627, 0.0593) : is601 ? (0.299, 0.114) : (0.2126, 0.0722)
        let kg = 1 - kr - kb

        let maxV: Float = tenBit ? 1023 : 255
        let yOff: Float = full ? 0 : (tenBit ? 64.0 : 16.0) / maxV
        let cOff: Float = (tenBit ? 512.0 : 128.0) / maxV
        let sy: Float = full ? 1 : maxV / (tenBit ? 876.0 : 219.0)
        let sc: Float = full ? 1 : maxV / (tenBit ? 896.0 : 224.0)
        let sampleScale: Float = tenBit ? 65535.0 / 65472.0 : 1
        let m = simd_float3x3(columns: (
            simd_float3(sy, sy, sy),
            simd_float3(0, -2 * (1 - kb) * kb / kg, 2 * (1 - kb)) * sc,
            simd_float3(2 * (1 - kr), -2 * (1 - kr) * kr / kg, 0) * sc))
        return FrameInfo(
            uniforms: Uniforms(m: m, offset: simd_float3(yOff, cOff, cOff),
                               chroma: simd_float4(chromaShift, 0, 0, 0), scale: sampleScale),
            clearUniforms: ClearUniforms(m: m, offset: simd_float3(yOff, cOff, cOff),
                                         chroma: simd_float4(chromaShift, 0, 0, 0),
                                         scale: sampleScale, hdr: isPQ ? 1 : 0, cleanup: 0),
            isTenBit: tenBit, isHDR: isPQ)
    }
```

## Requested source excerpt 3 — readyPool resolution and exactCopy / sharpness

```swift
                    if self.renderStop { self.lock.unlock(); stop = true; return }
                    let hasPending = !self.pending.isEmpty
                    let mode = self.upscalingMode
                    let resolution = self.targetResolution.outputSize(for: self.cachedDrawableSize)
                    let out = mode == .off ? self.cachedDrawableSize : resolution
                    let hdr = self.hdrActive
                    let generation = self.settingsGeneration
                    let can = self.cachedHasWindow
                    let paused = self.renderingPaused
                    self.lock.unlock()
                    guard can, hasPending, !paused, out.width > 0, out.height > 0 else { return }
                    self.lock.lock()
                    let readyDepth = self.ready.count
                    let tooMany = self.preRenderInFlight >= 2
                    let generationActive = self.isFrameGenerationActive
                    self.lock.unlock()
                    let maxReadyDepth = generationActive ? 2 : 1
                    guard readyDepth < maxReadyDepth, !tooMany else { return }
                    let poolFormat: MTLPixelFormat = .rgba16Float
                    guard self.readyPool.ensure(width: out.width, height: out.height,
                                                format: poolFormat),
                          let slot = self.readyPool.borrow() else { return }
```

```swift
        let exactCopy = viewW == ready.out.width && viewH == ready.out.height
        let hdrDrawable = drawable.texture.pixelFormat == .rgba16Float
        encoder.setRenderPipelineState(exactCopy
            ? (hdrDrawable ? copyPipelineHDR : copyPipeline)
            : (hdrDrawable ? fitPipelineHDR : fitPipeline))
        var fitSharpness: Float = 0
        if !exactCopy || hdrDrawable {
            lock.lock()
            let headroom = cachedEDRHeadroom
            fitSharpness = !exactCopy && ready.mode == .clear ? Float(sharpness) : 0
            lock.unlock()
            var fitUniforms = FitUniforms(
                sharpness: fitSharpness,
                hdr: hdrDrawable ? 1 : 0,
                headroom: hdrDrawable ? headroom : 1)
            encoder.setFragmentBytes(&fitUniforms, length: MemoryLayout<FitUniforms>.stride, index: 0)
        }
        if !loggedFitParams {
            loggedFitParams = true
            print(String(format: "render: fit hdr=%d exactCopy=%d sharpness=%.2f in=%dx%d drawable=%dx%d mode=%@ format=%d",
                         hdrDrawable ? 1 : 0, exactCopy ? 1 : 0, fitSharpness,
                         ready.out.width, ready.out.height, dstW, dstH,
                         ready.mode.rawValue, drawable.texture.pixelFormat.rawValue))
        }
```

## A/B runtime evidence collected

### HDR

- `stream: connected`
- `decoder: first frame 1920x1080 format 'x420' transfer SMPTE_ST_2084_PQ primaries ITU_R_2020 matrix ITU_R_2020 mastering false contentLight false`
- `decoder: raw x420 plane0 1920x1080 bpr=3840 baseAlign16=0 center=21248/0x5300..35136/0x8940 dark=6080/0x17c0..6080/0x17c0`
- `decoder: raw x420 Y PQ center=0.3059..0.5537 nits=10.818..156.470 dark=0.0354..0.0354 nits=0.028..0.028`
- `decoder: raw x420 plane1 960x540 bpr=3840 baseAlign16=0 center=32192/0x7dc0..34944/0x8880 dark=32704/0x7fc0..33536/0x8300`
- `render: HDR EDR metadata maxNits 203 (headroom 1.000)`
- `render: fit hdr=1 exactCopy=0 sharpness=0.45 in=3840x2160 drawable=1512x850 mode=clear format=115`
- Later: `render: HDR EDR metadata maxNits 720 (headroom 4.000)`
- Later: `render: EDR headroom current=4.000 potential=16.000 screen=Built-in Retina Display`

### SDR

- `decoder: first frame 1920x1080 format '420v' transfer ITU_R_709_2 primaries ITU_R_709_2 matrix ITU_R_709_2 mastering false contentLight false`
- `render: fit hdr=0 exactCopy=0 sharpness=0.45 in=3840x2160 drawable=3024x1700 mode=clear format=80`

### Observations from A/B logs

- HDR and SDR both use `mode=clear`, `exactCopy=0`, and effective `sharpness=0.45`.
- Input texture to `fitfrag` is `3840x2160` in both cases.
- Drawable sizes differed in these windowed captures: HDR `1512x850`, SDR `3024x1700`. This is a confound; a valid A/B must use identical fullscreen geometry.
- The sampled HDR dark region decoded to PQ `0.0354` / `0.028 nits`; this matches the reported brightness-calibration dark-detail problem and does not change with metadata max-luminance alone.

## Missing evidence requiring the exact UI page

The captures above were taken from whatever PS5 page was active; they were not guaranteed to be the same brightness-calibration page with the `R★` mark. To close the remaining question, set the exact brightness-calibration page (slider default 15), hold the same fullscreen geometry, and run SDR then HDR. The new logs already print:

- effective fit parameters (`hdr`, `exactCopy`, `sharpness`, input/output sizes, mode, pixel format)
- raw 10-bit Y/CbCr ranges plus PQ/nits for Y
- current and potential EDR headroom

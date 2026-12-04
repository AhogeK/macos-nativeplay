/// Optional 1080p second pass used only by EnhancementProbe. It sharpens luma contrast in the
/// perceptual (sqrt-linear) domain and applies one shared RGB delta, bounded by the local 3x3
/// per-channel min/max so chroma differences survive.
public let clampedCasShaderSource = """
struct ClampedCasUniforms { float strength; };

static float clampedCasLuma(float3 c) {
    return dot(c, float3(0.2126, 0.7152, 0.0722));
}

static float3 clampedCasRead(texture2d<float> src, int2 p, int2 size) {
    int x = min(max(p.x, 0), size.x - 1);
    int y = min(max(p.y, 0), size.y - 1);
    return src.read(uint2(x, y)).rgb;
}

fragment float4 clampedCasFrag(VOut in [[stage_in]],
                               texture2d<float> src [[texture(0)]],
                               constant ClampedCasUniforms &u [[buffer(0)]]) {
    int2 size = int2(int(src.get_width()), int(src.get_height()));
    int2 p = int2(in.uv * float2(size));
    float3 center = clampedCasRead(src, p, size);
    float strength = clamp(u.strength, 0.0, 1.0);
    if (strength <= 0.0) { return float4(center, 1.0); }

    float3 lo = center;
    float3 hi = center;
    float centerLuma = clampedCasLuma(center);
    float lumaMin = centerLuma;
    float lumaMax = centerLuma;
    float lumaSum = centerLuma;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x == 0 && y == 0) { continue; }
            float3 v = clampedCasRead(src, p + int2(x, y), size);
            float vLuma = clampedCasLuma(v);
            lo = min(lo, v);
            hi = max(hi, v);
            lumaMin = min(lumaMin, vLuma);
            lumaMax = max(lumaMax, vLuma);
            lumaSum += vLuma;
        }
    }

    // Quantization ripple in flat regions must not be amplified; edges keep the full response.
    float centerP = sqrt(max(centerLuma, 0.0));
    float pMin = sqrt(max(lumaMin, 0.0));
    float pMax = sqrt(max(lumaMax, 0.0));
    float meanP = sqrt(max(lumaSum / 9.0, 0.0));
    float contrastGate = smoothstep(0.04, 0.18, pMax - pMin);
    float sharpenedP = max(centerP + (centerP - meanP) * 0.5, 0.0);
    float deltaLinear = (sharpenedP * sharpenedP - centerP * centerP) * strength * contrastGate;

    // One shared delta preserves chroma. The intersection of per-channel headroom keeps every
    // channel inside the local 3x3 range even at clamp boundaries.
    float minDelta = max(max(lo.r - center.r, lo.g - center.g), lo.b - center.b);
    float maxDelta = min(min(hi.r - center.r, hi.g - center.g), hi.b - center.b);
    if (minDelta > maxDelta) { return float4(center, 1.0); }
    float d = clamp(deltaLinear, minDelta, maxDelta);
    return float4(clamp(center + float3(d), lo, hi), 1.0);
}
"""

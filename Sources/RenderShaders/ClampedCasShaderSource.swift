/// Shared Clamped CAS helpers and the final present fragment. The 3x3 kernel steps in source
/// texels even when the final pass writes to a larger drawable; one RGB delta preserves chroma.
/// `clampedCasFrag` remains for offline comparisons.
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

static float3 clampedCasSharpen(texture2d<float> src, int2 p, int2 size, float strength) {
    float3 center = clampedCasRead(src, p, size);
    strength = clamp(strength, 0.0, 1.0);
    if (strength <= 0.0) { return center; }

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
    if (minDelta > maxDelta) { return center; }
    float d = clamp(deltaLinear, minDelta, maxDelta);
    return clamp(center + float3(d), lo, hi);
}

fragment float4 clampedCasFrag(VOut in [[stage_in]],
                               texture2d<float> src [[texture(0)]],
                               constant ClampedCasUniforms &u [[buffer(0)]]) {
    int2 size = int2(int(src.get_width()), int(src.get_height()));
    int2 p = int2(in.uv * float2(size));
    return float4(clampedCasSharpen(src, p, size, u.strength), 1.0);
}

fragment float4 linearCopyFrag(VOut in [[stage_in]],
                               texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    return float4(src.sample(s, in.uv).rgb, 1.0);
}

struct PresentUniforms { float4 geometry; float4 render; };

fragment float4 finalPresentFrag(VOut in [[stage_in]],
                                  texture2d<float> src [[texture(0)]],
                                  constant PresentUniforms &u [[buffer(0)]],
                                  constant float *transfer [[buffer(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = clamp(in.uv * u.geometry.xy + u.geometry.zw, float2(0.0), float2(1.0));
    float2 size = float2(src.get_width(), src.get_height());
    int2 p = int2(uv * size);
    float3 color = u.render.x > 0.001
        ? clampedCasSharpen(src, p, int2(size), u.render.x)
        : src.sample(s, uv).rgb;
    if (u.render.y > 0.5) {
        float3 pq = clamp(color, 0.0, 1.0);
        return float4(hdrMapToHeadroom(hdrLiftShadows(hdrPQToLinear(pq) * 100.0, 0.45), u.render.z), 1.0);
    }
    float3 v = clamp(color, 0.0, 1.0);
    float3 outColor = float3(transfer[clamp(uint(v.r * 4095.0), 0u, 4095u)],
                             transfer[clamp(uint(v.g * 4095.0), 0u, 4095u)],
                             transfer[clamp(uint(v.b * 4095.0), 0u, 4095u)]);
    outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
    return float4(outColor, 1.0);
}
"""

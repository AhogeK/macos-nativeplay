/// Clear path: linear-light single-pass Lanczos reconstruction and 4-tap chroma upsampling.
/// Native mode copies the same colour-converted 1080p result unchanged; EnhancementProbe
/// retains the legacy shaders separately for offline comparisons.
public let clearShaderSource = """
struct ClearUniforms {
    float3x3 m;
    float3 offset;
    float4 chroma;
    float scale;
    float hdr;
    float cleanup;
    uint restorationMode;
    float restorationStrength;
};
struct ClearScaleUniforms { float hdr; };

static float3 bt1886ToLinear(float3 c) {
    return pow(max(c, 0.0), float3(2.4));
}
static float3 linearToBt1886(float3 c) {
    return pow(max(c, 0.0), float3(1.0 / 2.4));
}
static float3 pqToLinear(float3 c) {
    const float m1 = 0.1593017578125;
    const float m2 = 78.84375;
    const float c1 = 0.8359375;
    const float c2 = 18.8515625;
    const float c3 = 18.6875;
    float3 e = pow(max(c, 0.0), float3(1.0 / m2));
    float3 num = max(e - c1, 0.0);
    float3 den = c2 - c3 * e;
    return pow(num / max(den, 0.000001), float3(1.0 / m1));
}
static float3 pqFromLinear(float3 c) {
    const float m1 = 0.1593017578125;
    const float m2 = 78.84375;
    const float c1 = 0.8359375;
    const float c2 = 18.8515625;
    const float c3 = 18.6875;
    float3 p = pow(max(c, 0.0), float3(m1));
    return pow((c1 + c2 * p) / (1.0 + c3 * p), float3(m2));
}
static float3 encodedToLinear(float3 c, float hdr) {
    return hdr > 0.5 ? pqToLinear(c) : bt1886ToLinear(c);
}
static float3 linearToEncoded(float3 c, float hdr) {
    return hdr > 0.5 ? pqFromLinear(c) : linearToBt1886(c);
}



// libplacebo-style logit transform before scaling (maps linear light to an
// unbounded sigmoid domain where 0 -> 0 and 1 -> 1).
static float sigmoidizeSDR(float x) {
    const float center = 0.75;
    const float slope = 6.5;
    const float offset = 1.0 / (1.0 + exp(slope * center));
    const float scale = 1.0 / (1.0 + exp(slope * (center - 1.0))) - offset;
    float c = clamp(x, 0.0, 1.0);
    float sig = clamp(c * scale + offset, 0.000001, 0.999999);
    return (log(sig / (1.0 - sig)) - log(offset / (1.0 - offset))) / slope;
}
static float3 sigmoidizeSDR3(float3 x) {
    return float3(sigmoidizeSDR(x.r), sigmoidizeSDR(x.g), sigmoidizeSDR(x.b));
}
// Inverse logit after scaling. Its flat ends suppress negative-lobe undershoot
// instead of amplifying it into a pure-black rim.
static float unsigmoidizeSDR(float y) {
    const float center = 0.75;
    const float slope = 6.5;
    const float offset = 1.0 / (1.0 + exp(slope * center));
    const float scale = 1.0 / (1.0 + exp(slope * (center - 1.0))) - offset;
    float bias = log(offset / (1.0 - offset));
    float v = clamp(y, 0.0, 1.0);
    float raw = 1.0 / (1.0 + exp(-(v * slope + bias)));
    return clamp((raw - offset) / scale, 0.0, 1.0);
}
static float3 unsigmoidizeSDR3(float3 y) {
    return float3(unsigmoidizeSDR(y.r), unsigmoidizeSDR(y.g), unsigmoidizeSDR(y.b));
}


static float4 cubicWeights(float t) {
    float t2 = t * t;
    float t3 = t2 * t;
    return float4(-0.5 * t + t2 - 0.5 * t3,
                  1.0 - 2.5 * t2 + 1.5 * t3,
                  0.5 * t + 2.0 * t2 - 1.5 * t3,
                  -0.5 * t2 + 0.5 * t3);
}

// 4-tap bicubic chroma with the HEVC left-sited chroma phase applied by the
// caller. Chroma is sampled in encoded space: its values are not a physical
// light quantity like luma and cubic over/undershoot is clamped.
static float2 chromaBicubic(texture2d<float> chroma, texture2d<float> luma,
                            float2 lumaUV, float2 chromaUV, float hdr) {
    constexpr sampler linear_s(filter::linear, address::clamp_to_edge);
    constexpr sampler nearest_s(filter::nearest, address::clamp_to_edge);
    float2 size = float2(chroma.get_width(), chroma.get_height());
    float2 coord = chromaUV * size - 0.5;
    float2 base = floor(coord);
    float2 f = coord - base;
    float2 lumaDelta = lumaUV - chromaUV;
    float centerLuma = luma.sample(linear_s, lumaUV).r;
    float2 c = float2(0.0);
    float2 lo = float2(1.0);
    float2 hi = float2(0.0);
    float wsum = 0.0;
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            float2 p = (base + float2(float(x), float(y)) + 0.5) / size;
            float wx = x == 0 ? (1.0 - f.x) : f.x;
            float wy = y == 0 ? (1.0 - f.y) : f.y;
            float l = luma.sample(linear_s, p + lumaDelta).r;
            float d = l - centerLuma;
            float w = wx * wy * exp(-(d * d) / 0.0018);
            float2 s = chroma.sample(nearest_s, clamp(p, 0.0, 1.0)).rg;
            lo = min(lo, s);
            hi = max(hi, s);
            c += s * w;
            wsum += w;
        }
    }
    float2 outColor = c / max(wsum, 0.0001);
    return hdr > 0.5 ? clamp(outColor, lo, hi) : clamp(outColor, 0.0, 1.0);
}
static float debandHash(float2 p) {
    return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
}

static float3 sampleEncodedRGB(texture2d<float> luma, texture2d<float> chroma,
                               float2 uv, constant ClearUniforms &u) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 cuv = uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
    float3 ycc = float3(luma.sample(s, uv).r, chroma.sample(s, cuv).rg) * u.scale - u.offset;
    return clamp(u.m * ycc, 0.0, 1.0);
}

// RGB-domain deband on the 1080p stream before BT.1886 / sigmoidize. Four
// symmetric wide-radius samples straddle HEVC's flat gradient steps; a sample
// outside threshold protects text and icon edges without a 3x3 fetch loop.
static float3 debandRGB(texture2d<float> luma, texture2d<float> chroma,
                        float2 uv, constant ClearUniforms &u) {
    float2 size = float2(luma.get_width(), luma.get_height());
    float2 texel = 1.0 / size;
    float2 pixel = floor(uv * size);
    float3 center = sampleEncodedRGB(luma, chroma, uv, u);
    float3 lo = center, hi = center;
    for (int yy = -1; yy <= 1; ++yy) {
        for (int xx = -1; xx <= 1; ++xx) {
            if (xx == 0 && yy == 0) { continue; }
            float3 s = sampleEncodedRGB(luma, chroma, uv + float2(float(xx), float(yy)) * texel, u);
            lo = min(lo, s);
            hi = max(hi, s);
        }
    }
    float localRange = max(max(hi.r - lo.r, hi.g - lo.g), hi.b - lo.b);
    if (localRange >= 0.025) { return center; }
    float a = debandHash(pixel) * 6.2831853;
    float d = 16.0 * (0.4 + 0.6 * debandHash(pixel + 17.0));
    float2 o = float2(cos(a), sin(a)) * d * texel;
    float2 q = float2(-o.y, o.x);
    float3 s0 = sampleEncodedRGB(luma, chroma, uv + o, u);
    float3 s1 = sampleEncodedRGB(luma, chroma, uv - o, u);
    float3 s2 = sampleEncodedRGB(luma, chroma, uv + q, u);
    float3 s3 = sampleEncodedRGB(luma, chroma, uv - q, u);
    float3 avg = (s0 + s1 + s2 + s3) * 0.25;
    const float threshold = 0.016;
    float3 metric = abs(center - avg);
    float3 t = clamp((float3(threshold) - metric) / float3(threshold * 0.5), 0.0, 1.0);
    t = t * t * (3.0 - 2.0 * t);
    float3 maxDiff = max(max(abs(center - s0), abs(center - s1)),
                         max(abs(center - s2), abs(center - s3)));
    float3 edge = 1.0 - step(float3(threshold), maxDiff);
    float3 w = t * edge;
    float3 rec = mix(center, avg, w);
    float grain = (debandHash(pixel + 43.0) - 0.5) * 2.0 * 0.006;
    float gate = step(2.0 / 255.0, dot(center, float3(0.2126, 0.7152, 0.0722)));
    return clamp(rec + grain * w * gate, 0.0, 1.0);
}

// Phase A luma restoration: a soft-gated 3x3 average. The flatness gate keeps
// text and hard edges out of the filter; the strength is applied again by the
// caller so strength=0 is exactly the base image.
static float restorationLuma(texture2d<float> luma, float2 uv, float2 texel,
                             float strength) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float center = luma.sample(s, uv).r;
    float sum = center;
    float lo = center, hi = center;
    for (int yy = -1; yy <= 1; ++yy) {
        for (int xx = -1; xx <= 1; ++xx) {
            if (xx == 0 && yy == 0) { continue; }
            float v = luma.sample(s, uv + float2(float(xx), float(yy)) * texel).r;
            sum += v;
            lo = min(lo, v);
            hi = max(hi, v);
        }
    }
    float range = hi - lo;
    float flatGate = 1.0 - smoothstep(0.035, 0.12, range);
    float mean = sum / 9.0;
    return mix(center, mean, clamp(strength, 0.0, 1.0) * flatGate);
}

// Chroma is reconstructed at its native 960x540 resolution and only averaged
// across samples whose luma is close. The luma probe sits at the chroma
// sample's own position, so a luma jump or a restored edge returns the base
// bicubic chroma instead of bleeding colour across text and saturated UI.
static float2 restorationChroma(texture2d<float> luma, texture2d<float> chroma,
                                float2 uv, float2 cuv, float2 baseChroma,
                                float restoredLuma, float strength) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float centerLuma = luma.sample(s, uv).r;
    float2 center = chroma.sample(s, cuv).rg;
    if (abs(restoredLuma - centerLuma) > 0.02) { return baseChroma; }
    float2 sum = center;
    float2 lo = center, hi = center;
    int count = 1;
    float2 ctexel = 1.0 / float2(chroma.get_width(), chroma.get_height());
    for (int yy = -1; yy <= 1; ++yy) {
        for (int xx = -1; xx <= 1; ++xx) {
            if (xx == 0 && yy == 0) { continue; }
            float2 offset = float2(float(xx), float(yy));
            float nl = luma.sample(s, uv + offset * ctexel).r;
            if (abs(nl - centerLuma) > 0.04) { continue; }
            float2 nc = chroma.sample(s, cuv + offset * ctexel).rg;
            sum += nc;
            lo = min(lo, nc);
            hi = max(hi, nc);
            count += 1;
        }
    }
    float range = max(hi.x - lo.x, hi.y - lo.y);
    float flatGate = 1.0 - smoothstep(0.04, 0.16, range);
    float2 mean = sum / float(count);
    return mix(baseChroma, mean, clamp(strength, 0.0, 1.0) * flatGate);
}

fragment float4 clearfrag(VOut in [[stage_in]],
                          texture2d<float> luma [[texture(0)]],
                          texture2d<float> chroma [[texture(1)]],
                          constant ClearUniforms &u [[buffer(0)]],
                          constant float *forward [[buffer(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
    float2 baseChroma = chromaBicubic(chroma, luma, in.uv, cuv, u.hdr);
    float2 cr = baseChroma;
    if (u.chroma.y > 0.5) { cr = float2(0.5); }
    float3 ycc = float3(luma.sample(s, in.uv).r, cr.r, cr.g) * u.scale - u.offset;
    float3 rgb = clamp(u.m * ycc, 0.0, 1.0);
    if (u.hdr > 0.5) { return float4(rgb, 1.0); }
    rgb = clamp(rgb, 0.0, 1.0);
    if (u.restorationMode == 1u) {
        float strength = clamp(u.restorationStrength, 0.0, 1.0);
        float2 texel = 1.0 / float2(luma.get_width(), luma.get_height());
        float rl = restorationLuma(luma, in.uv, texel, strength);
        float2 rc = restorationChroma(luma, chroma, in.uv, cuv, baseChroma, rl, strength);
        if (u.chroma.y > 0.5) { rc = float2(0.5); }
        float3 rycc = float3(rl, rc.r, rc.g) * u.scale - u.offset;
        float3 restored = clamp(u.m * rycc, 0.0, 1.0);
        rgb = mix(rgb, restored, strength);
    } else if (u.restorationMode == 2u || u.cleanup > 0.5) {
        // `cleanup` keeps Classic on the legacy deband path; mode 2 is the offline comparison.
        rgb = debandRGB(luma, chroma, in.uv, u);
    }
    float3 lin = float3(forward[clamp(uint(rgb.r * 4095.0), 0u, 4095u)],
                        forward[clamp(uint(rgb.g * 4095.0), 0u, 4095u)],
                        forward[clamp(uint(rgb.b * 4095.0), 0u, 4095u)]);
    return float4(lin, 1.0);
}


fragment float4 ewaLanczos(VOut in [[stage_in]],
                           texture2d<float> src [[texture(0)]],
                           constant ClearScaleUniforms &u [[buffer(0)]],
                           constant half *lut [[buffer(1)]],
                           constant float *transfer [[buffer(2)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    const float R = 2.1912;
    const float R2 = R * R;
    float2 size = float2(src.get_width(), src.get_height());
    float2 invSize = 1.0 / size;
    float2 srcPos = in.uv * size;
    float2 base = floor(srcPos - 0.5);
    float3 c = float3(0.0);
    float wsum = 0.0;
    float3 lo2 = float3(1.0);
    float3 hi2 = float3(0.0);
    const float invR2 = 1.0 / R2;
    const float4 taps[13] = {
        float4( 0.0,  0.0, 0.0 * invR2, 0.0),
        float4( 0.0,  1.0, 1.0 * invR2, 0.0),
        float4( 1.0,  0.0, 1.0 * invR2, 0.0),
        float4( 0.0, -1.0, 1.0 * invR2, 0.0),
        float4(-1.0,  0.0, 1.0 * invR2, 0.0),
        float4( 1.0,  1.0, 2.0 * invR2, 0.0),
        float4(-1.0,  1.0, 2.0 * invR2, 0.0),
        float4( 1.0, -1.0, 2.0 * invR2, 0.0),
        float4(-1.0, -1.0, 2.0 * invR2, 0.0),
        float4( 0.0,  2.0, 4.0 * invR2, 0.0),
        float4( 2.0,  0.0, 4.0 * invR2, 0.0),
        float4( 0.0, -2.0, 4.0 * invR2, 0.0),
        float4(-2.0,  0.0, 4.0 * invR2, 0.0)
    };
    for (uint i = 0; i < 13; ++i) {
        float2 samplePos = base + taps[i].xy + 0.5;
        float r2 = taps[i].z;
        float idx = clamp(r2, 0.0, 1.0) * 127.0;
        uint li = min(uint(idx), 126u);
        float w = mix(float(lut[li]), float(lut[li + 1]), idx - float(li));
        float2 uv = samplePos * invSize;
        float4 sample = src.sample(s, uv);
        c += sample.rgb * w;
        wsum += w;
    }
    for (int y = 0; y <= 1; ++y) {
        for (int x = 0; x <= 1; ++x) {
            float2 samplePos = base + float2(float(x), float(y)) + 0.5;
            float4 sample = src.sample(s, samplePos * invSize);
            lo2 = min(lo2, sample.rgb); hi2 = max(hi2, sample.rgb);
        }
    }
    c /= max(wsum, 0.0001);
    c = mix(c, clamp(c, lo2, hi2), 0.65);
    if (u.hdr > 0.5) {
        return float4(c, 1.0);
    }
    float3 v = float3(max(c, 0.0));
    float3 outColor = float3(transfer[clamp(uint(v.r * 4095.0), 0u, 4095u)],
                             transfer[clamp(uint(v.g * 4095.0), 0u, 4095u)],
                             transfer[clamp(uint(v.b * 4095.0), 0u, 4095u)]);
    return float4(outColor, 1.0);
}
"""

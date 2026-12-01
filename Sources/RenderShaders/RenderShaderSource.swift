/// Shader program shared by the live renderer and the offline enhancement probe.
/// Keep the pipeline layouts in this file and the Swift `Uniforms` struct in sync.
public let renderShaderSource = """
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float2 uv; };
static float finalDither(float2 pos) {
    float n1 = fract(sin(dot(pos, float2(12.9898, 78.233))) * 43758.5453);
    float n2 = fract(sin(dot(pos + 17.0, float2(39.3467, 11.135))) * 24634.6345);
    return (n1 + n2) - 1.0;
}
struct Uniforms { float3x3 m; float3 offset; float4 chroma; float scale; };
struct FitUniforms { float sharpness; float hdr; float headroom; };

constant float3 RCAS_LUMA = float3(0.2126, 0.7152, 0.0722);


// ST 2084 EOTF on the legal PQ code range [0, 1]. Code 1 maps to 1.0
// (10000 nits); CAEDRMetadata opticalOutputScale 100 makes EDR 1.0 = 100 nits.
static float3 hdrPQToLinear(float3 pq) {
    const float m1 = 0.1593017578125;
    const float m2 = 78.84375;
    const float c1 = 0.8359375;
    const float c2 = 18.8515625;
    const float c3 = 18.6875;
    float3 e = pow(clamp(pq, 0.0, 1.0), float3(1.0 / m2));
    float3 num = max(e - c1, 0.0);
    float3 den = c2 - c3 * e;
    return pow(num / max(den, 0.000001), float3(1.0 / m1));
}

static float3 hdrLiftShadows(float3 lin, float blackLiftNits) {
    float y = dot(lin, float3(0.2627, 0.6780, 0.0593));
    if (y <= 1e-7 || blackLiftNits <= 0.0) { return lin; }
    float liftScale = blackLiftNits / 100.0;
    float fade = 1.0 - smoothstep(0.0, 0.20, y);
    float liftedY = y + liftScale * (1.0 - exp(-y / 0.0015)) * fade;
    return lin * (liftedY / y);
}

vertex VOut vmain(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}
fragment float4 fmain(VOut in [[stage_in]],
                      texture2d<float> luma [[texture(0)]],
                      texture2d<float> chroma [[texture(1)]],
                      constant Uniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    // Chroma is a quarter of the luma resolution, so a hardware bilinear fetch is a two-pixel
    // blur on colour edges: the faithful reconstruction of a 4:2:0 source. H.264/HEVC 4:2:0 is
    // left-sited by default; the shift lines it up with the centred luma samples.
    float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
    float3 ycc = float3(luma.sample(s, in.uv).r, chroma.sample(s, cuv).rg) * u.scale - u.offset;
    // Clamp before any transfer function: negative YUV excursions must never reach pow().
    float3 rgb = clamp(u.m * ycc, 0.0, 1.0);
    return float4(rgb, 1.0);
}

// Catmull-Rom is sharper than the compositor's bilinear stretch without Lanczos ringing.
static float4 catmullWeights(float t) {
    float t2 = t * t;
    float t3 = t2 * t;
    return float4(-0.5 * t + t2 - 0.5 * t3,
                  1.0 - 2.5 * t2 + 1.5 * t3,

                  0.5 * t + 2.0 * t2 - 1.5 * t3,
                  -0.5 * t2 + 0.5 * t3);
}
// Resample in PQ, not linear light: a -7.4% Catmull-Rom lobe on a 10->1000 nit
// edge would subtract ~73 nits in linear light and produce a black halo.
fragment float4 pfrag(VOut in [[stage_in]],
                      texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float2 size = float2(src.get_width(), src.get_height());
    float2 coord = in.uv * size - 0.5;
    float2 base = floor(coord);
    float2 f = coord - base;
    float4 wx = catmullWeights(f.x);
    float4 wy = catmullWeights(f.y);
    float4 c = float4(0.0);
    float3 lo = float3(1.0), hi = float3(0.0);
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            float2 uv = (base + float2(float(x - 1), float(y - 1)) + 0.5) / size;
            float4 sample = src.sample(s, clamp(uv, 0.0, 1.0));
            c += sample * wx[x] * wy[y];
            if (x >= 1 && x <= 2 && y >= 1 && y <= 2) {
                lo = min(lo, sample.rgb); hi = max(hi, sample.rgb);
            }
        }
    }
    float3 outColor = clamp(c.rgb, lo, hi);
    outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
    return float4(outColor, 1.0);
}
// Lanczos-3 is the clarity path: its six-tap kernel keeps more source frequency than
// Catmull-Rom, so 1080p text arrives at 4K with less interpolation blur instead of
// relying on an edge-contrast pass. Slightly more ringing; no RCAS.
static float lanczosWeight(float x) {
    x = abs(x);
    if (x < 0.0001) { return 1.0; }
    if (x >= 3.0) { return 0.0; }
    const float pi = 3.14159265358979323846;
    float px = pi * x;
    return (sin(px) / px) * (sin(px / 3.0) / (px / 3.0));
}
static float lanczosSharpWeight(float x) {
    return lanczosWeight(x / 0.98125058);
}
fragment float4 lanczosHfrag(VOut in [[stage_in]],
                             texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float2 size = float2(src.get_width(), src.get_height());
    float coord = in.uv.x * size.x - 0.5;
    float base = floor(coord);
    float f = coord - base;
    float4 c = float4(0.0);
    float wsum = 0.0;
    for (int x = -2; x <= 3; ++x) {
        float w = lanczosSharpWeight(f - float(x));
        float2 uv = float2((base + float(x) + 0.5) / size.x, in.uv.y);
        c += src.sample(s, clamp(uv, 0.0, 1.0)) * w;
        wsum += w;
    }
    c /= max(wsum, 0.0001);
    return float4(max(c.rgb, 0.0), 1.0);
}
fragment float4 lanczosVfrag(VOut in [[stage_in]],
                             texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float2 size = float2(src.get_width(), src.get_height());
    float coord = in.uv.y * size.y - 0.5;
    float base = floor(coord);
    float f = coord - base;
    float4 c = float4(0.0);
    float wsum = 0.0;
    for (int y = -2; y <= 3; ++y) {
        float w = lanczosSharpWeight(f - float(y));
        float2 uv = float2(in.uv.x, (base + float(y) + 0.5) / size.y);
        c += src.sample(s, clamp(uv, 0.0, 1.0)) * w;
        wsum += w;
    }
    c /= max(wsum, 0.0001);
    float lo = 1.0, hi = 0.0;
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            float2 uv = (base + float2(float(x), float(y)) + 0.5) / size;
            float v = dot(src.sample(s, clamp(uv, 0.0, 1.0)).rgb, float3(0.2126, 0.7152, 0.0722));
            lo = min(lo, v);
            hi = max(hi, v);
        }
    }
    float y = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));
    float yc = mix(clamp(y, lo, hi), y, 0.2);
    c.rgb += (yc - y);
    return float4(max(c.rgb, 0.0), 1.0);
}
fragment float4 copyfrag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float3 outColor = src.sample(s, in.uv).rgb;
    outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
    return float4(outColor, 1.0);
}
fragment float4 copyfragHDR(VOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                            constant FitUniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float3 pq = clamp(src.sample(s, in.uv).rgb, 0.0, 1.0);
    return float4(hdrLiftShadows(hdrPQToLinear(pq) * 100.0, 0.45), 1.0);
}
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
        float hdrBoost = u.hdr > 0.5 ? 2.2 : 1.0;
        float outY = clamp(e + delta * hdrBoost * endGate, min(mn1, e), max(mx1, e));
        outColor = base + (outY - e);
    }
    if (u.hdr > 0.5) {
        float3 pq = clamp(outColor, 0.0, 1.0);
        return float4(hdrLiftShadows(hdrPQToLinear(pq) * 100.0, 0.45), 1.0);
    }
    outColor = clamp(outColor + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
    return float4(outColor, 1.0);
}
fragment float4 catmullclamp(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float2 size = float2(src.get_width(), src.get_height());
    float2 coord = in.uv * size - 0.5;
    float2 base = floor(coord);
    float2 f = coord - base;
    float4 wx = catmullWeights(f.x);
    float4 wy = catmullWeights(f.y);
    float4 c = float4(0.0);
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            float2 uv = (base + float2(float(x - 1), float(y - 1)) + 0.5) / size;
            c += src.sample(s, clamp(uv, 0.0, 1.0)) * wx[x] * wy[y];
        }
    }
    float lo = 1.0, hi = 0.0;
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            float2 uv = (base + float2(float(x), float(y)) + 0.5) / size;
            float v = dot(src.sample(s, clamp(uv, 0.0, 1.0)).rgb, float3(0.2126, 0.7152, 0.0722));
            lo = min(lo, v);
            hi = max(hi, v);
        }
    }
    float y = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));
    float yc = clamp(y, lo, hi);
    return float4(max(c.rgb + (yc - y), 0.0), 1.0);
}

// FSR1 EASU (12-tap), simplified analysis branch, luma-only. The final 2x2 clamp is
// part of the algorithm and keeps PQ peaks inside the four source pixels.
static float2 easuTap(float2 off, float2 dir, float2 len, float lob, float clp, float c) {
    float2 v = float2(dot(off, dir), dot(off, float2(-dir.y, dir.x)));
    v *= len;
    float d2 = min(dot(v, v), clp);
    float wB = (2.0 / 5.0) * d2 - 1.0;
    float wA = lob * d2 - 1.0;
    wB *= wB;
    wA *= wA;
    wB = (25.0 / 16.0) * wB - (25.0 / 16.0 - 1.0);
    float w = wB * wA;
    return float2(c * w, w);
}

static void easuSet(thread float2 &dir, thread float &len, float2 pp,
                    float b, float c, float i, float j, float f, float e,
                    float k, float l, float h, float g, float o, float n) {
    float4 w = float4((1.0 - pp.x) * (1.0 - pp.y), pp.x * (1.0 - pp.y),
                      (1.0 - pp.x) * pp.y, pp.x * pp.y);
    float lA = dot(w, float4(b, c, f, g));
    float lB = dot(w, float4(e, f, i, j));
    float lC = dot(w, float4(f, g, j, k));
    float lD = dot(w, float4(g, h, k, l));
    float lE = dot(w, float4(j, k, n, o));
    float lenX = max(abs(lD - lC), abs(lC - lB));
    float dirX = lD - lB;
    lenX = clamp(abs(dirX) / max(lenX, 0.0001), 0.0, 1.0);
    lenX *= lenX;
    float lenY = max(abs(lE - lC), abs(lC - lA));
    float dirY = lE - lA;
    lenY = clamp(abs(dirY) / max(lenY, 0.0001), 0.0, 1.0);
    lenY *= lenY;
    len = lenX + lenY;
    dir = float2(dirX, dirY);
}

fragment float4 easu(VOut in [[stage_in]],
                     texture2d<float> luma [[texture(0)]],
                     texture2d<float> chroma [[texture(1)]],
                     constant Uniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 size = float2(luma.get_width(), luma.get_height());
    float2 pp = in.uv * size - 0.5;
    float2 fp = floor(pp);
    pp -= fp;
    float2 pt = 1.0 / size;
    float2 b = (fp + float2(0.5, -0.5)) * pt;
    float2 c = (fp + float2(1.5, -0.5)) * pt;
    float2 e = (fp + float2(-0.5, 0.5)) * pt;
    float2 f = (fp + float2(0.5, 0.5)) * pt;
    float2 g = (fp + float2(1.5, 0.5)) * pt;
    float2 h = (fp + float2(2.5, 0.5)) * pt;
    float2 i = (fp + float2(-0.5, 1.5)) * pt;
    float2 j = (fp + float2(0.5, 1.5)) * pt;
    float2 k = (fp + float2(1.5, 1.5)) * pt;
    float2 l = (fp + float2(2.5, 1.5)) * pt;
    float2 n = (fp + float2(0.5, 2.5)) * pt;
    float2 o = (fp + float2(1.5, 2.5)) * pt;
    float bL = luma.sample(s, clamp(b, 0.0, 1.0)).r;
    float cL = luma.sample(s, clamp(c, 0.0, 1.0)).r;
    float eL = luma.sample(s, clamp(e, 0.0, 1.0)).r;
    float fL = luma.sample(s, clamp(f, 0.0, 1.0)).r;
    float gL = luma.sample(s, clamp(g, 0.0, 1.0)).r;
    float hL = luma.sample(s, clamp(h, 0.0, 1.0)).r;
    float iL = luma.sample(s, clamp(i, 0.0, 1.0)).r;
    float jL = luma.sample(s, clamp(j, 0.0, 1.0)).r;
    float kL = luma.sample(s, clamp(k, 0.0, 1.0)).r;
    float lL = luma.sample(s, clamp(l, 0.0, 1.0)).r;
    float nL = luma.sample(s, clamp(n, 0.0, 1.0)).r;
    float oL = luma.sample(s, clamp(o, 0.0, 1.0)).r;
    float2 dir = float2(0.0);
    float len = 0.0;
    easuSet(dir, len, pp, bL, cL, iL, jL, fL, eL, kL, lL, hL, gL, oL, nL);
    float dirR = dot(dir, dir);
    bool zro = dirR < (1.0 / 32768.0);
    dirR = zro ? 1.0 : 1.0 / sqrt(max(dirR, 0.0000001));
    dir = zro ? float2(1.0, 0.0) : dir;
    dir *= dirR;
    len *= 0.5;
    len *= len;
    float stretch = dot(dir, dir) / max(max(abs(dir.x), abs(dir.y)), 0.0001);
    float2 len2 = float2(1.0 + (stretch - 1.0) * len, 1.0 - 0.5 * len);
    float lob = 0.5 + (0.25 - 0.04 - 0.5) * len;
    float clp = 1.0 / lob;
    float2 a = float2(0.0);
    a += easuTap(float2(0.0, -1.0) - pp, dir, len2, lob, clp, bL);
    a += easuTap(float2(1.0, -1.0) - pp, dir, len2, lob, clp, cL);
    a += easuTap(float2(-1.0, 1.0) - pp, dir, len2, lob, clp, iL);
    a += easuTap(float2(0.0, 1.0) - pp, dir, len2, lob, clp, jL);
    a += easuTap(float2(0.0, 0.0) - pp, dir, len2, lob, clp, fL);
    a += easuTap(float2(-1.0, 0.0) - pp, dir, len2, lob, clp, eL);
    a += easuTap(float2(1.0, 1.0) - pp, dir, len2, lob, clp, kL);
    a += easuTap(float2(2.0, 1.0) - pp, dir, len2, lob, clp, lL);
    a += easuTap(float2(2.0, 0.0) - pp, dir, len2, lob, clp, hL);
    a += easuTap(float2(1.0, 0.0) - pp, dir, len2, lob, clp, gL);
    a += easuTap(float2(1.0, 2.0) - pp, dir, len2, lob, clp, oL);
    a += easuTap(float2(0.0, 2.0) - pp, dir, len2, lob, clp, nL);
    float yv = a.x / max(a.y, 0.0001);
    float lo = min(min(fL, gL), min(jL, kL));
    float hi = max(max(fL, gL), max(jL, kL));
    yv = clamp(yv, lo, hi);
    float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
    float3 ycc = float3(yv, chroma.sample(s, cuv).rg) * u.scale - u.offset;
    return float4(saturate(u.m * ycc), 1.0);
}
// HDR probe helpers: PQ code values and linear 10000-nit normalized values.
static float pq_to_linear(float v) {
    v = clamp(v, 0.0, 1.0);
    float m1 = 0.1593017578125;
    float m2 = 78.84375;
    float c1 = 0.8359375;
    float c2 = 18.8515625;
    float c3 = 18.6875;
    float p = pow(v, 1.0 / m2);
    return pow(max(p - c1, 0.0) / max(c2 - c3 * p, 0.0001), 1.0 / m1);
}
static float linear_to_pq(float v) {
    v = max(v, 0.0);
    float m1 = 0.1593017578125;
    float m2 = 78.84375;
    float c1 = 0.8359375;
    float c2 = 18.8515625;
    float c3 = 18.6875;
    float l = pow(v, m1);
    return pow((c1 + c2 * l) / (1.0 + c3 * l), m2);
}
fragment float4 pqlinear(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float3 v = src.sample(s, in.uv).rgb;
    return float4(pq_to_linear(v.r) * 100.0, pq_to_linear(v.g) * 100.0, pq_to_linear(v.b) * 100.0, 1.0);
}
fragment float4 linearpq(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float3 v = src.sample(s, in.uv).rgb;
    return float4(linear_to_pq(v.r * 0.01), linear_to_pq(v.g * 0.01), linear_to_pq(v.b * 0.01), 1.0);
}
struct CombineUniforms { float3x3 m; float3 offset; float4 chroma; float scale; float strength; float clampOn; float hdr; };
fragment float4 lumacnn(VOut in [[stage_in]],
                        texture2d<float> cnn [[texture(0)]],
                        texture2d<float> luma [[texture(1)]],
                        texture2d<float> chroma [[texture(2)]],
                        constant CombineUniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float2 size = float2(luma.get_width(), luma.get_height());
    float2 coord = in.uv * size - 0.5;
    float2 base = floor(coord);
    float2 f = coord - base;
    float4 wx = catmullWeights(f.x);
    float4 wy = catmullWeights(f.y);
    float catY = 0.0;
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            float2 uv = (base + float2(float(x - 1), float(y - 1)) + 0.5) / size;
            catY += luma.sample(s, clamp(uv, 0.0, 1.0)).r * wx[x] * wy[y];
        }
    }
    float lo = 1.0, hi = 0.0;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            float2 uv = (base + float2(float(x), float(y)) + 0.5) / size;
            float v = luma.sample(s, clamp(uv, 0.0, 1.0)).r;
            lo = min(lo, v);
            hi = max(hi, v);
        }
    }
    float n = cnn.sample(s, in.uv).r;
    n = mix(n, clamp(n, lo, hi), u.clampOn * 0.5);
    float hiWeight = u.hdr > 0.5 ? smoothstep(0.55, 0.80, catY) : 0.0;
    float yv = catY + u.strength * (1.0 - 0.85 * hiWeight) * (n - catY);
    float2 cuv = in.uv + float2(u.chroma.x / float(chroma.get_width()), 0.0);
    float3 ycc = float3(yv, chroma.sample(s, cuv).rg) * u.scale - u.offset;
    return float4(saturate(u.m * ycc), 1.0);
}
struct RcasUniforms { float sharpness; float hdr; };
fragment float4 rcas(VOut in [[stage_in]],
                     texture2d<float> src [[texture(0)]],
                     constant RcasUniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float2 t = 1.0 / float2(src.get_width(), src.get_height());
    float3 base = src.sample(s, in.uv).rgb;
    if (u.sharpness <= 0.001) { return float4(base, 1.0); }
    float b = dot(src.sample(s, in.uv + float2(0.0, -t.y)).rgb, float3(0.2126, 0.7152, 0.0722));
    float d = dot(src.sample(s, in.uv + float2(-t.x, 0.0)).rgb, float3(0.2126, 0.7152, 0.0722));
    float e = dot(base, float3(0.2126, 0.7152, 0.0722));
    float f = dot(src.sample(s, in.uv + float2(t.x, 0.0)).rgb, float3(0.2126, 0.7152, 0.0722));
    float h = dot(src.sample(s, in.uv + float2(0.0, t.y)).rgb, float3(0.2126, 0.7152, 0.0722));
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
    if (u.hdr > 0.5) {
        delta = delta > 0.0 ? delta * (1.0 - smoothstep(0.65, 0.80, e)) : delta;
    }
    float outY = clamp(e + delta, min(mn1, e), max(mx1, e));
    return float4(base + (outY - e), 1.0);
}
"""

// Copyright (c) 2021 Advanced Micro Devices, Inc. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.
//
// MSL port of AMD FidelityFX FSR 1.0 EASU + RCAS.
// Algorithm source: GPUOpen-Effects/FidelityFX-FSR, ffx-fsr/ffx_fsr1.h
// (FsrEasuConOffset, FsrEasuF, FsrRcasCon, FsrRcasF).
// Gather ordering was checked against chiaki-ng gui/res/shaders/FSR.glsl.

public let fsrShaderSource = """

// con0: output integer pixel -> input pixel position (includes FsrEasuConOffset input offset).
// con1.xy: reciprocal input resource size; con1.zw: anchor of the upper 2x2 gather.
// con2.xy / con2.zw / con3.xy: offsets to the three lower 2x2 gathers.
// viewport.xy: output origin; viewport.zw: output size in pixels.
struct FsrEasuUniforms {
    float4 con0;
    float4 con1;
    float4 con2;
    float4 con3;
    float4 viewport;
};

struct FsrRcasUniforms { float sharpness; float4 contentRect; };
struct FsrRcasHdrUniforms { float sharpness; float4 contentRect; float4 render; };

// 4096-entry LUT maps linear RGB [0, 1] to display-referred perceptual RGB [0, 1].
static float3 fsrApplyTransfer(float3 linearRGB, constant float *transfer) {
    float3 v = clamp(linearRGB, 0.0, 1.0);
    return float3(transfer[clamp(uint(v.r * 4095.0), 0u, 4095u)],
                  transfer[clamp(uint(v.g * 4095.0), 0u, 4095u)],
                  transfer[clamp(uint(v.b * 4095.0), 0u, 4095u)]);
}

// MSL has no portable four-channel gather; explicit nearest fetches keep the
// official FSR gather order without bitcasts or derivatives.
static float3 fsrEasuFetch(texture2d<float> src, float2 uv,
                           constant float *transfer) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float3 linearRGB = src.sample(s, clamp(uv, 0.0, 1.0)).rgb;
    return fsrApplyTransfer(linearRGB, transfer);
}

// HDR intermediates are normalized ST.2084 PQ after limited-range decode. FSR edge
// analysis expects a display-referred nonlinear domain, so use the perceptual shoulder
// already used by the frame-generation proxy.
static float3 fsrHdrPqToPerceptual(float3 pq) {
    float3 t = clamp(pq, 0.0, 1.0);
    return (2.1 * t) / (1.0 + 1.1 * t);
}

static float3 fsrHdrPerceptualToPq(float3 perceptual) {
    float3 u = clamp(perceptual, 0.0, 1.0);
    float3 t = u / (2.1 - 1.1 * u);
    return clamp(t, 0.0, 1.0);
}

static float3 fsrEasuHdrFetch(texture2d<float> src, float2 uv) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    return clamp(src.sample(s, clamp(uv, 0.0, 1.0)).rgb, 0.0, 1.0);
}

// EASU uses luma only for edge analysis; the filter result keeps all RGB channels.
static float fsrEasuLuma(float3 c) {
    return c.b * 0.5 + (c.r * 0.5 + c.g);
}

// HDR edge analysis applies the perceptual shoulder to luma only; filter taps stay in PQ.
static float fsrHdrLuma(float3 pq) {
    return fsrEasuLuma(fsrHdrPqToPerceptual(pq));
}

static void fsrEasuSet(thread float2 &dir, thread float &len, float w,
                       float lA, float lB, float lC, float lD, float lE) {
    float dc = lD - lC;
    float cb = lC - lB;
    float lenX = clamp(abs(lD - lB) / max(max(abs(dc), abs(cb)), 1e-8), 0.0, 1.0);
    lenX *= lenX;
    float ec = lE - lC;
    float ca = lC - lA;
    float lenY = clamp(abs(lE - lA) / max(max(abs(ec), abs(ca)), 1e-8), 0.0, 1.0);
    lenY *= lenY;
    dir += float2(lD - lB, lE - lA) * w;
    len += (lenX + lenY) * w;
}

static float4 fsrEasuTap(float2 off, float2 dir, float2 len,
                         float lob, float clp, float3 c) {
    float2 v = float2(dot(off, dir), dot(off, float2(-dir.y, dir.x)));
    v *= len;
    float d2 = min(dot(v, v), clp);
    float wB = (2.0 / 5.0) * d2 - 1.0;
    float wA = lob * d2 - 1.0;
    wB *= wB;
    wA *= wA;
    wB = (25.0 / 16.0) * wB - (25.0 / 16.0 - 1.0);
    float w = wB * wA;
    return float4(c * w, w);
}

fragment float4 fsrEasuFrag(VOut in [[stage_in]],
                            texture2d<float> src [[texture(0)]],
                            constant FsrEasuUniforms &u [[buffer(0)]],
                            constant float *transfer [[buffer(1)]]) {
    float2 outSize = max(u.viewport.zw, float2(1.0));
    float2 local = clamp(in.pos.xy - u.viewport.xy, float2(0.0), outSize - float2(1.0));
    float2 ip = floor(local);

    float2 pp = ip * u.con0.xy + u.con0.zw;
    float2 fp = floor(pp);
    pp -= fp;

    // p0..p3 are the four official gather anchors. Their half-texel offsets below
    // reproduce the FSR 12-tap stencil in the top-left-origin Metal texture frame.
    float2 invSize = u.con1.xy;
    float2 p0 = fp * invSize + u.con1.zw;
    float2 p1 = p0 + u.con2.xy;
    float2 p2 = p0 + u.con2.zw;
    float2 p3 = p0 + u.con3.xy;
    float2 h = 0.5 * invSize;

    float3 b = fsrEasuFetch(src, p0 + float2(-h.x,  h.y), transfer);
    float3 c = fsrEasuFetch(src, p0 + float2( h.x,  h.y), transfer);
    float3 f = fsrEasuFetch(src, p0 + float2(-h.x, 3.0 * h.y), transfer);
    float3 g = fsrEasuFetch(src, p0 + float2( h.x, 3.0 * h.y), transfer);

    float3 i = fsrEasuFetch(src, p1 + float2(-h.x,  h.y), transfer);
    float3 j = fsrEasuFetch(src, p1 + float2( h.x,  h.y), transfer);
    float3 e = fsrEasuFetch(src, p1 + float2(-h.x, -h.y), transfer);

    float3 k = fsrEasuFetch(src, p2 + float2(-h.x,  h.y), transfer);
    float3 l = fsrEasuFetch(src, p2 + float2( h.x,  h.y), transfer);
    float3 hTap = fsrEasuFetch(src, p2 + float2( h.x, -h.y), transfer);

    float3 o = fsrEasuFetch(src, p3 + float2( h.x, -h.y), transfer);
    float3 n = fsrEasuFetch(src, p3 + float2(-h.x, -h.y), transfer);

    float bL = fsrEasuLuma(b);
    float cL = fsrEasuLuma(c);
    float iL = fsrEasuLuma(i);
    float jL = fsrEasuLuma(j);
    float fL = fsrEasuLuma(f);
    float eL = fsrEasuLuma(e);
    float kL = fsrEasuLuma(k);
    float lL = fsrEasuLuma(l);
    float hL = fsrEasuLuma(hTap);
    float gL = fsrEasuLuma(g);
    float oL = fsrEasuLuma(o);
    float nL = fsrEasuLuma(n);

    float2 dir = float2(0.0);
    float len = 0.0;
    float2 oneMinusPP = float2(1.0) - pp;
    fsrEasuSet(dir, len, oneMinusPP.x * oneMinusPP.y, bL, eL, fL, gL, jL);
    fsrEasuSet(dir, len, pp.x * oneMinusPP.y, cL, fL, gL, hL, kL);
    fsrEasuSet(dir, len, oneMinusPP.x * pp.y, fL, iL, jL, kL, nL);
    fsrEasuSet(dir, len, pp.x * pp.y, gL, jL, kL, lL, oL);

    float dirR = dot(dir, dir);
    bool zeroDir = dirR < (1.0 / 32768.0);
    dir = zeroDir ? float2(1.0, 0.0) : dir * rsqrt(max(dirR, 1e-8));
    len = len * 0.5;
    len *= len;
    float stretch = dot(dir, dir) / max(max(abs(dir.x), abs(dir.y)), 1e-8);
    float2 len2 = float2(1.0 + (stretch - 1.0) * len, 1.0 - 0.5 * len);
    float lob = 0.5 + ((1.0 / 4.0 - 0.04) - 0.5) * len;
    float clp = 1.0 / max(lob, 1e-8);

    float4 a = float4(0.0);
    a += fsrEasuTap(float2( 0.0, -1.0) - pp, dir, len2, lob, clp, b);
    a += fsrEasuTap(float2( 1.0, -1.0) - pp, dir, len2, lob, clp, c);
    a += fsrEasuTap(float2(-1.0,  1.0) - pp, dir, len2, lob, clp, i);
    a += fsrEasuTap(float2( 0.0,  1.0) - pp, dir, len2, lob, clp, j);
    a += fsrEasuTap(float2( 0.0,  0.0) - pp, dir, len2, lob, clp, f);
    a += fsrEasuTap(float2(-1.0,  0.0) - pp, dir, len2, lob, clp, e);
    a += fsrEasuTap(float2( 1.0,  1.0) - pp, dir, len2, lob, clp, k);
    a += fsrEasuTap(float2( 2.0,  1.0) - pp, dir, len2, lob, clp, l);
    a += fsrEasuTap(float2( 2.0,  0.0) - pp, dir, len2, lob, clp, hTap);
    a += fsrEasuTap(float2( 1.0,  0.0) - pp, dir, len2, lob, clp, g);
    a += fsrEasuTap(float2( 1.0,  2.0) - pp, dir, len2, lob, clp, o);
    a += fsrEasuTap(float2( 0.0,  2.0) - pp, dir, len2, lob, clp, n);

    float3 min4 = min(min(min(f, g), j), k);
    float3 max4 = max(max(max(f, g), j), k);
    float3 pix = clamp(a.rgb / max(a.w, 1e-8), min4, max4);
    return float4(clamp(pix, 0.0, 1.0), 1.0);
}

fragment float4 fsrEasuHdrFrag(VOut in [[stage_in]],
                               texture2d<float> src [[texture(0)]],
                               constant FsrEasuUniforms &u [[buffer(0)]]) {
    float2 outSize = max(u.viewport.zw, float2(1.0));
    float2 local = clamp(in.pos.xy - u.viewport.xy, float2(0.0), outSize - float2(1.0));
    float2 ip = floor(local);

    float2 pp = ip * u.con0.xy + u.con0.zw;
    float2 fp = floor(pp);
    pp -= fp;

    float2 invSize = u.con1.xy;
    float2 p0 = fp * invSize + u.con1.zw;
    float2 p1 = p0 + u.con2.xy;
    float2 p2 = p0 + u.con2.zw;
    float2 p3 = p0 + u.con3.xy;
    float2 h = 0.5 * invSize;

    float3 b = fsrEasuHdrFetch(src, p0 + float2(-h.x,  h.y));
    float3 c = fsrEasuHdrFetch(src, p0 + float2( h.x,  h.y));
    float3 f = fsrEasuHdrFetch(src, p0 + float2(-h.x, 3.0 * h.y));
    float3 g = fsrEasuHdrFetch(src, p0 + float2( h.x, 3.0 * h.y));
    float3 i = fsrEasuHdrFetch(src, p1 + float2(-h.x,  h.y));
    float3 j = fsrEasuHdrFetch(src, p1 + float2( h.x,  h.y));
    float3 e = fsrEasuHdrFetch(src, p1 + float2(-h.x, -h.y));
    float3 k = fsrEasuHdrFetch(src, p2 + float2(-h.x,  h.y));
    float3 l = fsrEasuHdrFetch(src, p2 + float2( h.x,  h.y));
    float3 hTap = fsrEasuHdrFetch(src, p2 + float2( h.x, -h.y));
    float3 o = fsrEasuHdrFetch(src, p3 + float2( h.x, -h.y));
    float3 n = fsrEasuHdrFetch(src, p3 + float2(-h.x, -h.y));

    float bL = fsrHdrLuma(b);
    float cL = fsrHdrLuma(c);
    float iL = fsrHdrLuma(i);
    float jL = fsrHdrLuma(j);
    float fL = fsrHdrLuma(f);
    float eL = fsrHdrLuma(e);
    float kL = fsrHdrLuma(k);
    float lL = fsrHdrLuma(l);
    float hL = fsrHdrLuma(hTap);
    float gL = fsrHdrLuma(g);
    float oL = fsrHdrLuma(o);
    float nL = fsrHdrLuma(n);

    float2 dir = float2(0.0);
    float len = 0.0;
    float2 oneMinusPP = float2(1.0) - pp;
    fsrEasuSet(dir, len, oneMinusPP.x * oneMinusPP.y, bL, eL, fL, gL, jL);
    fsrEasuSet(dir, len, pp.x * oneMinusPP.y, cL, fL, gL, hL, kL);
    fsrEasuSet(dir, len, oneMinusPP.x * pp.y, fL, iL, jL, kL, nL);
    fsrEasuSet(dir, len, pp.x * pp.y, gL, jL, kL, lL, oL);

    float dirR = dot(dir, dir);
    bool zeroDir = dirR < (1.0 / 32768.0);
    dir = zeroDir ? float2(1.0, 0.0) : dir * rsqrt(max(dirR, 1e-8));
    len = len * 0.5;
    len *= len;
    float stretch = dot(dir, dir) / max(max(abs(dir.x), abs(dir.y)), 1e-8);
    float2 len2 = float2(1.0 + (stretch - 1.0) * len, 1.0 - 0.5 * len);
    float lob = 0.5 + ((1.0 / 4.0 - 0.04) - 0.5) * len;
    float clp = 1.0 / max(lob, 1e-8);

    float4 a = float4(0.0);
    a += fsrEasuTap(float2( 0.0, -1.0) - pp, dir, len2, lob, clp, b);
    a += fsrEasuTap(float2( 1.0, -1.0) - pp, dir, len2, lob, clp, c);
    a += fsrEasuTap(float2(-1.0,  1.0) - pp, dir, len2, lob, clp, i);
    a += fsrEasuTap(float2( 0.0,  1.0) - pp, dir, len2, lob, clp, j);
    a += fsrEasuTap(float2( 0.0,  0.0) - pp, dir, len2, lob, clp, f);
    a += fsrEasuTap(float2(-1.0,  0.0) - pp, dir, len2, lob, clp, e);
    a += fsrEasuTap(float2( 1.0,  1.0) - pp, dir, len2, lob, clp, k);
    a += fsrEasuTap(float2( 2.0,  1.0) - pp, dir, len2, lob, clp, l);
    a += fsrEasuTap(float2( 2.0,  0.0) - pp, dir, len2, lob, clp, hTap);
    a += fsrEasuTap(float2( 1.0,  0.0) - pp, dir, len2, lob, clp, g);
    a += fsrEasuTap(float2( 1.0,  2.0) - pp, dir, len2, lob, clp, o);
    a += fsrEasuTap(float2( 0.0,  2.0) - pp, dir, len2, lob, clp, n);

    float3 min4 = min(min(min(f, g), j), k);
    float3 max4 = max(max(max(f, g), j), k);
    float3 pix = clamp(a.rgb / max(a.w, 1e-8), min4, max4);
    return float4(clamp(pix, 0.0, 1.0), 1.0);
}

static float3 fsrRcasFetch(texture2d<float> src, int2 p, int2 lo, int2 hi) {
    int2 q = clamp(p, lo, hi);
    return src.read(uint2(q)).rgb;
}

static float fsrRcasLuma(float3 c) {
    return c.b * 0.5 + (c.r * 0.5 + c.g);
}

// Signed reciprocal with a tiny guard; the RCAS limiter numerator can be negative.
static float fsrRcp(float x) {
    float ax = abs(x);
    return 1.0 / (ax < 1e-8 ? (x < 0.0 ? -1e-8 : 1e-8) : x);
}
static float3 fsrRcp3(float3 x) {
    return float3(fsrRcp(x.r), fsrRcp(x.g), fsrRcp(x.b));
}

fragment float4 fsrRcasFrag(VOut in [[stage_in]],
                            texture2d<float> src [[texture(0)]],
                            constant FsrRcasUniforms &u [[buffer(0)]]) {
    int2 p = int2(floor(in.pos.xy));
    int2 lo = int2(u.contentRect.xy);
    int2 hi = lo + int2(u.contentRect.zw) - int2(1);

    float3 b = fsrRcasFetch(src, p + int2( 0, -1), lo, hi);
    float3 d = fsrRcasFetch(src, p + int2(-1,  0), lo, hi);
    float3 e = fsrRcasFetch(src, p,                 lo, hi);
    float3 f = fsrRcasFetch(src, p + int2( 1,  0), lo, hi);
    float3 h = fsrRcasFetch(src, p + int2( 0,  1), lo, hi);

    float bL = fsrRcasLuma(b);
    float dL = fsrRcasLuma(d);
    float eL = fsrRcasLuma(e);
    float fL = fsrRcasLuma(f);
    float hL = fsrRcasLuma(h);

    // Official optional denoise path: suppress sharpening in low-contrast noise.
    float nz = 0.25 * (bL + dL + fL + hL) - eL;
    float lumaMax = max(max(max(bL, dL), max(eL, fL)), hL);
    float lumaMin = min(min(min(bL, dL), min(eL, fL)), hL);
    nz = clamp(abs(nz) * fsrRcp(lumaMax - lumaMin), 0.0, 1.0);
    nz = 1.0 - 0.5 * nz;

    float3 mn4 = min(min(b, d), min(f, h));
    float3 mx4 = max(max(b, d), max(f, h));

    float3 hitMin = min(mn4, e) * fsrRcp3(4.0 * mx4);
    float3 hitMax = (float3(1.0) - max(mx4, e)) * fsrRcp3(4.0 * mn4 - float3(4.0));
    float3 lobeRGB = max(-hitMin, hitMax);
    float lobe = max(-(0.25 - 1.0 / 16.0),
                     min(max(max(lobeRGB.r, lobeRGB.g), lobeRGB.b), 0.0));

    // FsrRcasCon(sharpness) semantics: sharpness is stops, 0 = maximum.
    lobe *= exp2(-clamp(u.sharpness, 0.0, 2.0)) * nz;

    float rcpL = fsrRcp(4.0 * lobe + 1.0);
    float3 pix = (lobe * (b + d + h + f) + e) * rcpL;
    return float4(clamp(pix + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0), 1.0);
}

fragment float4 fsrRcasHdrFrag(VOut in [[stage_in]],
                               texture2d<float> src [[texture(0)]],
                               constant FsrRcasHdrUniforms &u [[buffer(0)]]) {
    int2 p = int2(floor(in.pos.xy));
    int2 lo = int2(u.contentRect.xy);
    int2 hi = lo + int2(u.contentRect.zw) - int2(1);

    float3 b = fsrRcasFetch(src, p + int2( 0, -1), lo, hi);
    float3 d = fsrRcasFetch(src, p + int2(-1,  0), lo, hi);
    float3 e = fsrRcasFetch(src, p,                 lo, hi);
    float3 f = fsrRcasFetch(src, p + int2( 1,  0), lo, hi);
    float3 h = fsrRcasFetch(src, p + int2( 0,  1), lo, hi);

    float bL = fsrHdrLuma(b);
    float dL = fsrHdrLuma(d);
    float eL = fsrHdrLuma(e);
    float fL = fsrHdrLuma(f);
    float hL = fsrHdrLuma(h);

    float nz = 0.25 * (bL + dL + fL + hL) - eL;
    float lumaMax = max(max(max(bL, dL), max(eL, fL)), hL);
    float lumaMin = min(min(min(bL, dL), min(eL, fL)), hL);
    nz = clamp(abs(nz) * fsrRcp(lumaMax - lumaMin), 0.0, 1.0);
    nz = 1.0 - 0.5 * nz;

    float3 mn4 = min(min(b, d), min(f, h));
    float3 mx4 = max(max(b, d), max(f, h));

    float3 hitMin = min(mn4, e) * fsrRcp3(4.0 * mx4);
    float3 hitMax = (float3(1.0) - max(mx4, e)) * fsrRcp3(4.0 * mn4 - float3(4.0));
    float3 lobeRGB = max(-hitMin, hitMax);
    float lobe = max(-(0.25 - 1.0 / 16.0),
                     min(max(max(lobeRGB.r, lobeRGB.g), lobeRGB.b), 0.0));

    lobe *= exp2(-clamp(u.sharpness, 0.0, 2.0)) * nz;
    float rcpL = fsrRcp(4.0 * lobe + 1.0);
    float3 pix = (lobe * (b + d + h + f) + e) * rcpL;
    float3 pq = clamp(pix + finalDither(in.pos.xy) * (0.5 / 255.0), 0.0, 1.0);
    return float4(hdrMapToHeadroom(hdrLiftShadows(hdrPQToLinear(pq) * 100.0, 0.45),
                                   u.render.x), 1.0);
}
"""

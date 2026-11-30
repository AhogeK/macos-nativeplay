// Removes compression artifacts from the decoded frame before colour conversion (D toggles).
//
// At 30 Mbit/s the PS5's encoder flattens smooth areas (sky, fog, dark walls, skin) into visible steps:
// banding, plus faint 8x8 / 16x16 block edges where a gradient was coded as flat blocks. Colour
// conversion keeps those steps, so this pass undoes them first, on the decoded planes.
//
// Method (deband, as in mpv / libplacebo, with stricter edge guards): four samples are taken at a
// random direction and distance around each pixel. The average deviation and the symmetric midpoint
// test decide whether this is a smooth ramp. A 3x3 range mask rejects text, 1 px UI edges and real
// detail, and the final result is clamped to the threshold in code values of the original decode. Two passes run at
// 16 px and 32 px with the same threshold; the second samples the first result. Everything after
// the decode stays in half floats, so the reconstructed gradient isn't re-quantised.

import Metal

private let cleanerSource = """
#include <metal_stdlib>
using namespace metal;

struct Params { float threshold; float radius; float edge; float grain; uint seed; uint chroma; };

static float hash(uint2 p, uint s) {
    uint h = p.x * 1973u + p.y * 9277u + s * 26699u;
    h ^= h >> 15; h *= 0x2c1b3c6du; h ^= h >> 12; h *= 0x297a2d39u; h ^= h >> 15;
    return float(h & 0xffffu) / 65536.0;
}

// Works for any plane: luma (r) or chroma (rg); unused channels are ignored by the caller's format.
kernel void deband(texture2d<float, access::sample> src [[texture(0)]],
                   texture2d<float, access::write> dst [[texture(1)]],
                   texture2d<float, access::sample> anchor [[texture(2)]],
                   constant Params &p [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::pixel);
    float2 c = float2(gid) + 0.5;
    float4 orig = src.read(gid);

    // 3x3 range: real detail and 1 px UI edges reject smoothing outright.
    int2 mx = int2(src.get_width() - 1, src.get_height() - 1);
    float4 lo = orig, hi = orig;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 q = clamp(int2(gid) + int2(dx, dy), int2(0), mx);
            float4 v = src.read(uint2(q));
            lo = min(lo, v); hi = max(hi, v);
        }
    }
    float4 range = hi - lo;
    // Chroma is interleaved: one shared edge decision prevents Cb/Cr divergence on coloured edges.
    if (p.chroma != 0) {
        float shared = max(range.r, range.g);
        range = float4(shared, shared, shared, shared);
    }

    float a = hash(gid, p.seed * 2u) * 6.2831853;
    float d = p.radius * (0.4 + 0.6 * hash(gid, p.seed * 2u + 1u));
    float2 o = float2(cos(a), sin(a)) * d, q = float2(-o.y, o.x);
    float4 s0 = src.sample(s, c + o), s1 = src.sample(s, c - o);
    float4 s2 = src.sample(s, c + q), s3 = src.sample(s, c - q);
    float4 avg = (s0 + s1 + s2 + s3) * 0.25;
    float4 diff = abs(orig - avg);
    // A symmetric pair straddling a ramp averages to the centre; a 1 px line does not.
    float4 mid = max(abs(orig - 0.5 * (s0 + s1)), abs(orig - 0.5 * (s2 + s3)));
    float4 metric = max(diff, mid);

    float4 t = clamp((p.threshold - metric) / (p.threshold * 0.5), 0.0, 1.0);
    float4 soft = t * t * (3.0 - 2.0 * t);
    float4 edgeMask = 1.0 - smoothstep(p.edge * 0.6, p.edge, range);
    float4 w = soft * edgeMask;
    float4 rec = mix(orig, avg, w);
    // Clamp against the original decoded frame, not the previous ping-pong result.
    float4 truth = anchor.read(gid);
    rec = clamp(rec, truth - p.threshold, truth + p.threshold);
    // Light static grain only on the final luma pass; zero on chroma, edges and video-range black.
    float4 grainGate = step(16.5 / 255.0, truth);
    float4 g = (hash(gid, p.seed * 2u + 2u) - 0.5) * 2.0 * p.grain * w * grainGate;
    float4 outv = clamp(rec + g, truth - p.threshold, truth + p.threshold);
    dst.write(clamp(outv, 0.0, 1.0), gid);
}
"""

final class ArtifactCleaner {
    private let device: MTLDevice
    private let pipeline: MTLComputePipelineState
    private var lumaA: MTLTexture?
    private var lumaB: MTLTexture?
    private var chromaA: MTLTexture?
    private var chromaB: MTLTexture?

    private struct Params {
        var threshold: Float
        var radius: Float
        var edge: Float
        var grain: Float
        var seed: UInt32
        var chroma: UInt32
    }

    /// libplacebo pl_deband_default_params: threshold 3/1000, radius 16, grain 4/1000.
    var codes: Float = 0.765
    var edgeCodes: Float = 4
    var grainCodes: Float = 1.02
    /// Reach of the first pass in source pixels (the second doubles it).
    var radius: Float = 16

    init?(device: MTLDevice) {
        guard let lib = try? device.makeLibrary(source: cleanerSource, options: nil),
              let fn = lib.makeFunction(name: "deband"),
              let p = try? device.makeComputePipelineState(function: fn) else { return nil }
        self.device = device
        pipeline = p
    }

    private func texture(_ old: MTLTexture?, _ format: MTLPixelFormat, _ w: Int, _ h: Int) -> MTLTexture? {
        if let old, old.width == w, old.height == h, old.pixelFormat == format { return old }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Encodes the clean-up of both planes; returns cleaned luma and chroma (same normalised values as
    /// the inputs, as half floats). `bits` is the stream's bit depth (8 or 10).
    func encode(_ cb: MTLCommandBuffer, luma src: MTLTexture, chroma csrc: MTLTexture, bits: Int) -> (MTLTexture, MTLTexture)? {
        lumaA = texture(lumaA, .r16Float, src.width, src.height)
        lumaB = texture(lumaB, .r16Float, src.width, src.height)
        chromaA = texture(chromaA, .rg16Float, csrc.width, csrc.height)
        chromaB = texture(chromaB, .rg16Float, csrc.width, csrc.height)
        guard let lumaA, let lumaB, let chromaA, let chromaB,
              let enc = cb.makeComputeCommandEncoder() else { return nil }
        let code = 1 / Float((1 << bits) - 1)
        enc.setComputePipelineState(pipeline)
        func pass(_ s: MTLTexture, _ d: MTLTexture, _ anchor: MTLTexture,
                  _ r: Float, _ grain: Float, _ seed: UInt32, chroma: Bool) {
            var p = Params(threshold: codes * code, radius: r,
                           edge: edgeCodes * code, grain: grain,
                           seed: seed, chroma: chroma ? 1 : 0)
            enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0)
            enc.setTexture(s, index: 0)
            enc.setTexture(d, index: 1)
            enc.setTexture(anchor, index: 2)
            enc.dispatchThreads(MTLSize(width: d.width, height: d.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
        }
        // Grain only on the final luma pass; both final clamps anchor to the original decode.
        pass(src, lumaA, src, radius, 0, 0, chroma: false)
        pass(lumaA, lumaB, src, radius * 2, grainCodes * code, 1, chroma: false)
        pass(csrc, chromaA, csrc, radius / 2, 0, 2, chroma: true)
        pass(chromaA, chromaB, csrc, radius, 0, 3, chroma: true)
        enc.endEncoding()
        return (lumaB, chromaB)
    }
}

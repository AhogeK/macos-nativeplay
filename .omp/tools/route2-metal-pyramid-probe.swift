import CoreMedia
import CoreVideo
import Foundation
import Metal
import VideoToolbox

/// Offline handwritten 3-level Metal pyramid block-matching probe.
/// AI-only tool; no App runtime code is changed.

struct FixtureMeta: Decodable {
    let width: Int
    let height: Int
    let bytesPerRowY: Int
    let heightY: Int
    let bytesPerRowC: Int
    let heightC: Int
    let frames: Int
    let filePattern: String
}

struct BlockParams {
    let radius: Int32
    let upscale: Float
    let pad0: Float
    let pad1: Float
}

struct Options {
    var fixtures = ".omp/research/restoration/restoration-b/task4-heldout/fixtures/scene4-motion"
    var width = 480
    var height = 270
    var warmup = 20
    var iterations = 300
    var emitFrames: String?

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        while let arg = it.next() {
            switch arg {
            case "--fixtures": fixtures = it.next() ?? fixtures
            case "--width": width = Int(it.next() ?? "") ?? width
            case "--height": height = Int(it.next() ?? "") ?? height
            case "--warmup": warmup = Int(it.next() ?? "") ?? warmup
            case "--iterations": iterations = Int(it.next() ?? "") ?? iterations
            case "--emit-frames": emitFrames = it.next()
            default:
                FileHandle.standardError.write("unknown option \(arg)\n".data(using: .utf8)!)
            }
        }
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("route2-metal-pyramid: \(message)\n".data(using: .utf8)!)
    exit(2)
}

func percentile(_ values: [Double], _ fraction: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let rank = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * fraction)) - 1))
    return sorted[rank]
}

func makePool(_ attributes: [String: Any], label: String) -> CVPixelBufferPool {
    var pool: CVPixelBufferPool?
    let poolAttributes: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 4]
    let status = CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                         poolAttributes as CFDictionary,
                                         attributes as CFDictionary,
                                         &pool)
    guard status == kCVReturnSuccess, let pool else { fail("\(label) pool failed \(status)") }
    return pool
}

func buffer(from pool: CVPixelBufferPool, label: String) -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let aux: [String: Any] = [kCVPixelBufferPoolAllocationThresholdKey as String: 16]
    let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
        kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let pixelBuffer else { fail("\(label) buffer failed \(status)") }
    return pixelBuffer
}

func fill420(_ pixelBuffer: CVPixelBuffer, from data: Data, meta: FixtureMeta) -> Bool {
    guard CVPixelBufferGetWidth(pixelBuffer) == meta.width,
          CVPixelBufferGetHeight(pixelBuffer) == meta.height else { return false }
    CVPixelBufferLockBaseAddress(pixelBuffer, [])
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
    guard let yDst = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
          let cDst = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else { return false }
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
    let cStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
    data.withUnsafeBytes { raw in
        guard let src = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        for y in 0..<meta.heightY {
            memcpy(yDst.advanced(by: y * yStride),
                   src.advanced(by: y * meta.bytesPerRowY), meta.width)
        }
        for y in 0..<meta.heightC {
            memcpy(cDst.advanced(by: y * cStride),
                   src.advanced(by: meta.heightY * meta.bytesPerRowY + y * meta.bytesPerRowC),
                   meta.width)
        }
    }
    return true
}

func write420(_ pixelBuffer: CVPixelBuffer, to directory: URL, index: Int) {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    guard let y = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
          let c = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else { return }
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
    let cStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
    let yData = Data(bytes: y, count: yStride * CVPixelBufferGetHeight(pixelBuffer))
    let cData = Data(bytes: c, count: cStride * (CVPixelBufferGetHeight(pixelBuffer) / 2))
    try? yData.write(to: directory.appendingPathComponent(String(format: "frame-%03d-y.bin", index)))
    try? cData.write(to: directory.appendingPathComponent(String(format: "frame-%03d-c.bin", index)))
}

let options = Options(CommandLine.arguments)
let fixturesURL = URL(fileURLWithPath: options.fixtures, isDirectory: true)
guard let metaData = try? Data(contentsOf: fixturesURL.appendingPathComponent("meta.json")),
      let meta = try? JSONDecoder().decode(FixtureMeta.self, from: metaData) else {
    fail("cannot read fixture meta")
}
guard meta.width == 1920, meta.height == 1080, meta.frames >= 30 else { fail("fixtures must be 1080p") }

var inputFrames: [CVPixelBuffer] = []
for index in 0..<30 {
    guard let data = try? Data(contentsOf: fixturesURL.appendingPathComponent(
        String(format: meta.filePattern, index))) else { fail("cannot read fixture \(index)") }
    var pixelBuffer: CVPixelBuffer?
    let attrs: [String: Any] = [
        kCVPixelBufferWidthKey as String: 1920,
        kCVPixelBufferHeightKey as String: 1080,
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
    ]
    guard CVPixelBufferCreate(kCFAllocatorDefault, 1920, 1080,
                              kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                              attrs as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
          let pixelBuffer else { fail("input buffer create failed") }
    guard fill420(pixelBuffer, from: data, meta: meta) else { fail("input fill failed") }
    inputFrames.append(pixelBuffer)
}

guard let device = MTLCreateSystemDefaultDevice(),
      let commandQueue = device.makeCommandQueue() else { fail("Metal setup failed") }
var textureCache: CVMetalTextureCache?
guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache) == kCVReturnSuccess,
      let textureCache else { fail("texture cache failed") }

let outputPool = makePool([
    kCVPixelBufferWidthKey as String: 1920,
    kCVPixelBufferHeightKey as String: 1080,
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
], label: "output")
let outputBuffers = (0..<4).map { buffer(from: outputPool, label: "output-\($0)") }

let levels = [
    (w: max(16, options.width / 4), h: max(16, options.height / 4), radius: 6, upscale: 1),
    (w: max(16, options.width / 2), h: max(16, options.height / 2), radius: 4, upscale: 2),
    (w: options.width, h: options.height, radius: 2, upscale: 2),
]

func makeTexture(_ width: Int, _ height: Int, _ format: MTLPixelFormat) -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format, width: width, height: height, mipmapped: false)
    descriptor.usage = [.shaderRead, .shaderWrite]
    descriptor.storageMode = .private
    guard let texture = device.makeTexture(descriptor: descriptor) else { fail("texture create failed") }
    return texture
}

let pyramid0 = levels.map { makeTexture($0.w, $0.h, .r16Float) }
let pyramid1 = levels.map { makeTexture($0.w, $0.h, .r16Float) }
let flowForward = levels.map { makeTexture($0.w, $0.h, .rg16Float) }
let flowBackward = levels.map { makeTexture($0.w, $0.h, .rg16Float) }
let flowForwardSmooth = makeTexture(options.width, options.height, .rg16Float)
let flowBackwardSmooth = makeTexture(options.width, options.height, .rg16Float)
let low0 = makeTexture(options.width, options.height, .r16Float)
let low1 = makeTexture(options.width, options.height, .r16Float)

let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct BlockParams { int radius; float upscale; float pad0; float pad1; };

float patchCost(texture2d<float, access::sample> cur,
                texture2d<float, access::sample> ref,
                sampler s, float2 uv, float2 ruv, float2 size) {
    float csum = 0.0f;
    float rsum = 0.0f;
    for (int oy = -1; oy <= 1; oy++) {
        for (int ox = -1; ox <= 1; ox++) {
            float2 off = float2(ox, oy) / size;
            csum += cur.sample(s, clamp(uv + off, 0.001, 0.999)).r;
            rsum += ref.sample(s, clamp(ruv + off, 0.001, 0.999)).r;
        }
    }
    float cm = csum / 9.0f;
    float rm = rsum / 9.0f;
    float cost = 0.0f;
    for (int oy = -1; oy <= 1; oy++) {
        for (int ox = -1; ox <= 1; ox++) {
            float2 off = float2(ox, oy) / size;
            float c = cur.sample(s, clamp(uv + off, 0.001, 0.999)).r - cm;
            float r = ref.sample(s, clamp(ruv + off, 0.001, 0.999)).r - rm;
            cost += fabs(c - r);
        }
    }
    return cost;
}

float2 subpixelOffset(texture2d<float, access::sample> cur,
                      texture2d<float, access::sample> ref,
                      sampler s, float2 uv, float2 best, float cost, float2 size) {
    float l = patchCost(cur, ref, s, uv, clamp(uv + (best + float2(-1, 0)) / size, 0.001, 0.999), size);
    float r = patchCost(cur, ref, s, uv, clamp(uv + (best + float2( 1, 0)) / size, 0.001, 0.999), size);
    float u = patchCost(cur, ref, s, uv, clamp(uv + (best + float2(0, -1)) / size, 0.001, 0.999), size);
    float d = patchCost(cur, ref, s, uv, clamp(uv + (best + float2(0,  1)) / size, 0.001, 0.999), size);
    float dxDen = l - 2.0f * cost + r;
    float dyDen = u - 2.0f * cost + d;
    float dx = dxDen > 1e-5f ? clamp(0.5f * (l - r) / dxDen, -0.5f, 0.5f) : 0.0f;
    float dy = dyDen > 1e-5f ? clamp(0.5f * (u - d) / dyDen, -0.5f, 0.5f) : 0.0f;
    return float2(dx, dy);
}

kernel void downsample_full(texture2d<float, access::sample> luma [[texture(0)]],
                            texture2d<half, access::write> output [[texture(1)]],
                            sampler linear [[sampler(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5) / float2(output.get_width(), output.get_height());
    output.write(half(luma.sample(linear, uv).r), gid);
}

kernel void downsample_layer(texture2d<float, access::sample> input [[texture(0)]],
                             texture2d<half, access::write> output [[texture(1)]],
                             sampler linear [[sampler(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5) / float2(output.get_width(), output.get_height());
    output.write(half(input.sample(linear, uv).r), gid);
}

kernel void block_first(texture2d<float, access::sample> cur [[texture(0)]],
                        texture2d<float, access::sample> ref [[texture(1)]],
                        texture2d<half, access::write> flow [[texture(2)]],
                        sampler linear [[sampler(0)]],
                        constant BlockParams& params [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    float2 size = float2(flow.get_width(), flow.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float bestCost = 1e9f;
    float2 best = float2(0.0f);
    for (int y = -params.radius; y <= params.radius; y++) {
        for (int x = -params.radius; x <= params.radius; x++) {
            float2 candidate = float2(x, y);
            float2 ruv = clamp(uv + candidate / size, 0.001, 0.999);
            float cost = patchCost(cur, ref, linear, uv, ruv, size);
            if (cost < bestCost) { bestCost = cost; best = candidate; }
        }
    }
    best += subpixelOffset(cur, ref, linear, uv, best, bestCost, size);
    flow.write(half4(half(best.x), half(best.y), 0.0h, 0.0h), gid);
}

kernel void block_refine(texture2d<float, access::sample> cur [[texture(0)]],
                         texture2d<float, access::sample> ref [[texture(1)]],
                         texture2d<float, access::sample> prediction [[texture(2)]],
                         texture2d<half, access::write> flow [[texture(3)]],
                         sampler linear [[sampler(0)]],
                         constant BlockParams& params [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    float2 size = float2(flow.get_width(), flow.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float2 predicted = prediction.sample(linear, uv).xy * params.upscale;
    float bestCost = 1e9f;
    float2 best = predicted;
    for (int y = -params.radius; y <= params.radius; y++) {
        for (int x = -params.radius; x <= params.radius; x++) {
            float2 candidate = predicted + float2(x, y);
            float2 ruv = clamp(uv + candidate / size, 0.001, 0.999);
            float cost = patchCost(cur, ref, linear, uv, ruv, size);
            if (cost < bestCost) { bestCost = cost; best = candidate; }
        }
    }
    best += subpixelOffset(cur, ref, linear, uv, best, bestCost, size);
    flow.write(half4(half(best.x), half(best.y), 0.0h, 0.0h), gid);
}

kernel void warp_luma(texture2d<float, access::sample> luma0 [[texture(0)]],
                      texture2d<float, access::sample> luma1 [[texture(1)]],
                      texture2d<float, access::sample> flowForward [[texture(2)]],
                      texture2d<float, access::sample> flowBackward [[texture(3)]],
                      texture2d<half, access::write> outputLuma [[texture(4)]],
                      sampler linear [[sampler(0)]],
                      constant float2& flowScale [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    float2 full = float2(outputLuma.get_width(), outputLuma.get_height());
    float2 uv = (float2(gid) + 0.5) / full;
    float2 fwd = flowForward.sample(linear, uv).xy * flowScale;
    float2 bwd = flowBackward.sample(linear, uv).xy * flowScale;
    float2 p0 = clamp(uv - 0.5 * fwd / full, 0.001, 0.999);
    float2 p1Check = clamp(uv + 0.5 * fwd / full, 0.001, 0.999);
    float y0w = luma0.sample(linear, p0).r;
    float y1w = luma1.sample(linear, p1Check).r;
    float2 backAtForward = flowBackward.sample(linear, p1Check).xy * flowScale;
    float consistency = length(fwd + backAtForward);
    float original = luma0.sample(linear, uv).r;
    float edge = abs(luma0.sample(linear, clamp(uv + float2(1.0, 0.0) / full, 0.001, 0.999)).r
                   - luma0.sample(linear, clamp(uv - float2(1.0, 0.0) / full, 0.001, 0.999)).r)
               + abs(luma0.sample(linear, clamp(uv + float2(0.0, 1.0) / full, 0.001, 0.999)).r
                   - luma0.sample(linear, clamp(uv - float2(0.0, 1.0) / full, 0.001, 0.999)).r);
    float staticHud = (abs(luma1.sample(linear, uv).r - original) < 0.008) && (edge > 0.10) ? 1.0 : 0.0;
    float reliable = 1.0 - smoothstep(2.0, 8.0, consistency);
    reliable *= 1.0 - smoothstep(0.06, 0.22, fabs(y0w - y1w));
    float chosen = mix(y0w, y1w, 0.5);
    chosen = mix(original, chosen, reliable);
    chosen = mix(chosen, original, staticHud);
    outputLuma.write(half(chosen), gid);
}

kernel void warp_chroma(texture2d<float, access::sample> chroma0 [[texture(0)]],
                        texture2d<float, access::sample> chroma1 [[texture(1)]],
                        texture2d<float, access::sample> flowForward [[texture(2)]],
                        texture2d<float, access::sample> flowBackward [[texture(3)]],
                        texture2d<half, access::write> outputChroma [[texture(4)]],
                        sampler linear [[sampler(0)]],
                        constant float2& flowScale [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    float2 chromaSize = float2(outputChroma.get_width(), outputChroma.get_height());
    float2 uv = (float2(gid) + 0.5) / chromaSize;
    float2 full = chromaSize * 2.0f;
    float2 fwd = flowForward.sample(linear, uv).xy * flowScale;
    float2 bwd = flowBackward.sample(linear, uv).xy * flowScale;
    float2 p0 = clamp(uv - 0.5 * fwd / full, 0.001, 0.999);
    float2 p1Check = clamp(uv + 0.5 * fwd / full, 0.001, 0.999);
    float2 backAtForward = flowBackward.sample(linear, p1Check).xy * flowScale;
    float reliable = 1.0 - smoothstep(2.0, 8.0, length(fwd + backAtForward));
    float2 c0 = chroma0.sample(linear, p0).rg;
    float2 c1 = chroma1.sample(linear, p1Check).rg;
    float2 original = chroma0.sample(linear, uv).rg;
    float2 blended = mix(original, 0.5f * (c0 + c1), reliable);
    outputChroma.write(half4(blended.x, blended.y, 0.0h, 1.0h), gid);
}

kernel void smooth_flow(texture2d<float, access::sample> input [[texture(0)]],
                        texture2d<half, access::write> output [[texture(1)]],
                        sampler linear [[sampler(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    float2 size = float2(output.get_width(), output.get_height());
    float2 uv = (float2(gid) + 0.5) / size;
    float2 sum = 0.0f;
    float2 step = 1.5f / size;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            sum += input.sample(linear, clamp(uv + float2(x, y) * step, 0.001, 0.999)).xy;
        }
    }
    float2 averaged = sum / 9.0f;
    float2 center = input.sample(linear, uv).xy;
    float2 result = mix(center, averaged, 0.75f);
    output.write(half4(half(result.x), half(result.y), 0.0h, 0.0h), gid);
}
"""
guard let library = try? device.makeLibrary(source: shaderSource, options: nil) else {
    fail("shader compile failed")
}
func pipeline(_ name: String) -> MTLComputePipelineState {
    guard let function = library.makeFunction(name: name),
          let state = try? device.makeComputePipelineState(function: function) else {
        fail("pipeline \(name) failed")
    }
    return state
}
let downsampleFullPipeline = pipeline("downsample_full")
let downsampleLayerPipeline = pipeline("downsample_layer")
let blockFirstPipeline = pipeline("block_first")
let blockRefinePipeline = pipeline("block_refine")
let smoothPipeline = pipeline("smooth_flow")
let warpLumaPipeline = pipeline("warp_luma")
let warpChromaPipeline = pipeline("warp_chroma")

func metalTexture(_ pixelBuffer: CVPixelBuffer, format: MTLPixelFormat,
                  width: Int, height: Int, plane: Int) -> MTLTexture? {
    var texture: CVMetalTexture?
    let status = CVMetalTextureCacheCreateTextureFromImage(
        kCFAllocatorDefault, textureCache, pixelBuffer, nil,
        format, width, height, plane, &texture)
    guard status == kCVReturnSuccess, let texture else { return nil }
    return CVMetalTextureGetTexture(texture)
}

let inputY = inputFrames.map { metalTexture($0, format: .r8Unorm, width: 1920, height: 1080, plane: 0)! }
let inputC = inputFrames.map { metalTexture($0, format: .rg8Unorm, width: 960, height: 540, plane: 1)! }
let outputY = outputBuffers.map { metalTexture($0, format: .r8Unorm, width: 1920, height: 1080, plane: 0)! }
let outputC = outputBuffers.map { metalTexture($0, format: .rg8Unorm, width: 960, height: 540, plane: 1)! }
let samplerDescriptor = MTLSamplerDescriptor()
samplerDescriptor.minFilter = .linear
samplerDescriptor.magFilter = .linear
samplerDescriptor.sAddressMode = .clampToEdge
samplerDescriptor.tAddressMode = .clampToEdge
let sampler = device.makeSamplerState(descriptor: samplerDescriptor)!

func dispatch(_ encoder: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState,
              width: Int, height: Int, configure: (MTLComputeCommandEncoder) -> Void) {
    encoder.setComputePipelineState(pipeline)
    configure(encoder)
    let threads = MTLSize(width: 8, height: 8, depth: 1)
    let groups = MTLSize(width: (width + 7) / 8, height: (height + 7) / 8, depth: 1)
    encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
}

var params = levels.map { BlockParams(radius: Int32($0.radius), upscale: Float($0.upscale),
                                      pad0: 0, pad1: 0) }
let flowScale = SIMD2<Float>(Float(1920) / Float(options.width), Float(1080) / Float(options.height))
var timings: [Double] = []
var errorCount = 0
let total = options.warmup + options.iterations
let emitURL = options.emitFrames.map { URL(fileURLWithPath: $0, isDirectory: true) }
if let emitURL { try? FileManager.default.createDirectory(at: emitURL, withIntermediateDirectories: true) }

for frameNumber in 0..<total {
    let index = frameNumber % 30
    let nextIndex = (index + 1) % 30
    let slot = frameNumber % outputBuffers.count
    let started = CFAbsoluteTimeGetCurrent()
    guard let commandBuffer = commandQueue.makeCommandBuffer(),
          let encoder = commandBuffer.makeComputeCommandEncoder() else {
        errorCount += 1
        continue
    }
    encoder.setSamplerState(sampler, index: 0)
    dispatch(encoder, pipeline: downsampleFullPipeline, width: options.width, height: options.height) {
        $0.setTexture(inputY[index], index: 0); $0.setTexture(low0, index: 1)
    }
    dispatch(encoder, pipeline: downsampleFullPipeline, width: options.width, height: options.height) {
        $0.setTexture(inputY[nextIndex], index: 0); $0.setTexture(low1, index: 1)
    }
    for level in stride(from: 2, through: 0, by: -1) {
        let l = levels[level]
        let source0 = level == 2 ? low0 : pyramid0[level + 1]
        let source1 = level == 2 ? low1 : pyramid1[level + 1]
        dispatch(encoder, pipeline: downsampleLayerPipeline, width: l.w, height: l.h) {
            $0.setTexture(source0, index: 0); $0.setTexture(pyramid0[level], index: 1)
        }
        dispatch(encoder, pipeline: downsampleLayerPipeline, width: l.w, height: l.h) {
            $0.setTexture(source1, index: 0); $0.setTexture(pyramid1[level], index: 1)
        }
    }
    for level in 0..<3 {
        let l = levels[level]
        if level == 0 {
            dispatch(encoder, pipeline: blockFirstPipeline, width: l.w, height: l.h) {
                $0.setTexture(pyramid0[level], index: 0)
                $0.setTexture(pyramid1[level], index: 1)
                $0.setTexture(flowForward[level], index: 2)
                $0.setBytes(&params[level], length: MemoryLayout<BlockParams>.size, index: 0)
            }
            dispatch(encoder, pipeline: blockFirstPipeline, width: l.w, height: l.h) {
                $0.setTexture(pyramid1[level], index: 0)
                $0.setTexture(pyramid0[level], index: 1)
                $0.setTexture(flowBackward[level], index: 2)
                $0.setBytes(&params[level], length: MemoryLayout<BlockParams>.size, index: 0)
            }
        } else {
            dispatch(encoder, pipeline: blockRefinePipeline, width: l.w, height: l.h) {
                $0.setTexture(pyramid0[level], index: 0)
                $0.setTexture(pyramid1[level], index: 1)
                $0.setTexture(flowForward[level - 1], index: 2)
                $0.setTexture(flowForward[level], index: 3)
                $0.setBytes(&params[level], length: MemoryLayout<BlockParams>.size, index: 0)
            }
            dispatch(encoder, pipeline: blockRefinePipeline, width: l.w, height: l.h) {
                $0.setTexture(pyramid1[level], index: 0)
                $0.setTexture(pyramid0[level], index: 1)
                $0.setTexture(flowBackward[level - 1], index: 2)
                $0.setTexture(flowBackward[level], index: 3)
                $0.setBytes(&params[level], length: MemoryLayout<BlockParams>.size, index: 0)
            }
        }
    }
    dispatch(encoder, pipeline: smoothPipeline, width: options.width, height: options.height) {
        $0.setTexture(flowForward[2], index: 0)
        $0.setTexture(flowForwardSmooth, index: 1)
    }
    dispatch(encoder, pipeline: smoothPipeline, width: options.width, height: options.height) {
        $0.setTexture(flowBackward[2], index: 0)
        $0.setTexture(flowBackwardSmooth, index: 1)
    }
    dispatch(encoder, pipeline: warpLumaPipeline, width: 1920, height: 1080) {
        $0.setTexture(inputY[index], index: 0)
        $0.setTexture(inputY[nextIndex], index: 1)
        $0.setTexture(flowForwardSmooth, index: 2)
        $0.setTexture(flowBackwardSmooth, index: 3)
        $0.setTexture(outputY[slot], index: 4)
        var scale = flowScale
        $0.setBytes(&scale, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
    }
    dispatch(encoder, pipeline: warpChromaPipeline, width: 960, height: 540) {
        $0.setTexture(inputC[index], index: 0)
        $0.setTexture(inputC[nextIndex], index: 1)
        $0.setTexture(flowForwardSmooth, index: 2)
        $0.setTexture(flowBackwardSmooth, index: 3)
        $0.setTexture(outputC[slot], index: 4)
        var scale = flowScale
        $0.setBytes(&scale, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
    }
    encoder.endEncoding()
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    if commandBuffer.status != .completed { errorCount += 1; continue }

    let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000
    if frameNumber >= options.warmup {
        timings.append(elapsed)
        if let emitURL { write420(outputBuffers[slot], to: emitURL, index: frameNumber - options.warmup) }
    }
}

let result: [String: Any] = [
    "width": options.width,
    "height": options.height,
    "levels": 3,
    "warmup": options.warmup,
    "iterations": options.iterations,
    "errorCount": errorCount,
    "timingsMs": timings,
    "p50Ms": percentile(timings, 0.5),
    "p95Ms": percentile(timings, 0.95),
    "p99Ms": percentile(timings, 0.99),
    "maxMs": timings.max() ?? 0,
]
guard JSONSerialization.isValidJSONObject(result),
      let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) else {
    fail("cannot encode result")
}
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write("\n".data(using: .utf8)!)

import CoreMedia
import CoreVideo
import Foundation
import Metal
import VideoToolbox

/// Offline full-chain probe: 1080p 420v -> GPU downsample -> Apple optical flow ->
/// flow upsample + 1080p bidirectional warp -> 1080p 420v output. AI-only tool.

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

struct Options {
    var fixtures = ".omp/research/restoration/restoration-b/task4-heldout/fixtures/scene4-motion"
    var width = 480
    var height = 270
    var quality = "normal"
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
            case "--quality": quality = it.next() ?? quality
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
    FileHandle.standardError.write("route2-flow-warp: \(message)\n".data(using: .utf8)!)
    exit(2)
}

func percentile(_ values: [Double], _ fraction: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let rank = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * fraction)) - 1))
    return sorted[rank]
}

func normalized(_ value: Any?) -> Any {
    guard let value else { return NSNull() }
    if let number = value as? NSNumber { return number }
    if let text = value as? String { return text }
    if let array = value as? [Any] {
        if array.count == 1 { return normalized(array[0]) }
        return array.map { normalized($0) }
    }
    if let dict = value as? [String: Any] { return dict.mapValues { normalized($0) } }
    if let dict = value as? [CFString: Any] {
        var result: [String: Any] = [:]
        for (key, item) in dict { result[key as String] = normalized(item) }
        return result
    }
    return String(describing: value)
}

func normalizedDictionary(_ dictionary: [String: Any]?) -> [String: Any] {
    guard let dictionary else { return [:] }
    return dictionary.mapValues { normalized($0) }
}

func makePool(_ attributes: [String: Any], label: String, minimum: Int) -> CVPixelBufferPool {
    var pool: CVPixelBufferPool?
    let poolAttributes: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: minimum]
    let status = CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                         poolAttributes as CFDictionary,
                                         attributes as CFDictionary,
                                         &pool)
    guard status == kCVReturnSuccess, let pool else { fail("\(label) pool failed \(status)") }
    return pool
}

func buffer(from pool: CVPixelBufferPool, label: String) -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let aux: [String: Any] = [kCVPixelBufferPoolAllocationThresholdKey as String: 64]
    let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
        kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let pixelBuffer else { fail("\(label) buffer failed \(status)") }
    return pixelBuffer
}

func resolvedAttributes(_ attributes: [String: Any]) -> [String: Any] {
    var resolved: CFDictionary?
    let status = CVPixelBufferCreateResolvedAttributesDictionary(
        kCFAllocatorDefault, [attributes as CFDictionary] as CFArray, &resolved)
    guard status == kCVReturnSuccess, let resolved else { fail("attribute resolve failed \(status)") }
    return resolved as? [String: Any] ?? attributes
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
    let y = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
    let yData = Data(bytes: y, count: yStride * CVPixelBufferGetHeight(pixelBuffer))
    let c = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)!
    let cStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
    let cData = Data(bytes: c, count: cStride * (CVPixelBufferGetHeight(pixelBuffer) / 2))
    try? yData.write(to: directory.appendingPathComponent(String(format: "frame-%03d-y.bin", index)))
    try? cData.write(to: directory.appendingPathComponent(String(format: "frame-%03d-c.bin", index)))
}

let options = Options(CommandLine.arguments)
guard ["normal", "quality"].contains(options.quality) else { fail("--quality must be normal or quality") }
guard options.width > 0, options.height > 0 else { fail("invalid dimensions") }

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

guard VTOpticalFlowConfiguration.isSupported else { fail("optical flow unsupported") }
let quality: VTOpticalFlowConfiguration.QualityPrioritization = options.quality == "quality" ? .quality : .normal
guard let config = VTOpticalFlowConfiguration(
    frameWidth: options.width, frameHeight: options.height,
    qualityPrioritization: quality, revision: .revision1) else { fail("flow config failed") }

let sourceAttributes = resolvedAttributes(config.sourcePixelBufferAttributes)
let flowAttributes = resolvedAttributes(config.destinationPixelBufferAttributes)
guard let flowWidth = flowAttributes[kCVPixelBufferWidthKey as String] as? Int,
      let flowHeight = flowAttributes[kCVPixelBufferHeightKey as String] as? Int else {
    fail("missing flow dimensions")
}
let sourcePool = makePool(sourceAttributes, label: "flow source", minimum: 4)
let flowPool = makePool(flowAttributes, label: "flow destination", minimum: 4)
let outputPool = makePool([
    kCVPixelBufferWidthKey as String: 1920,
    kCVPixelBufferHeightKey as String: 1080,
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
], label: "output", minimum: 4)

var textureCache: CVMetalTextureCache?
guard let device = MTLCreateSystemDefaultDevice(),
      let commandQueue = device.makeCommandQueue(),
      CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache) == kCVReturnSuccess,
      let textureCache else {
    fail("Metal setup failed")
}

let shaderSource = """
#include <metal_stdlib>
using namespace metal;

kernel void downsample_luma(texture2d<float, access::sample> luma [[texture(0)]],
                            texture2d<half, access::write> output [[texture(1)]],
                            sampler linear [[sampler(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5) / float2(output.get_width(), output.get_height());
    float y = luma.sample(linear, uv).r;
    output.write(half4(y, y, y, 1.0h), gid);
}

kernel void warp_midpoint(texture2d<float, access::sample> luma0 [[texture(0)]],
                          texture2d<float, access::sample> luma1 [[texture(1)]],
                          texture2d<float, access::sample> flowForward [[texture(2)]],
                          texture2d<float, access::sample> flowBackward [[texture(3)]],
                          texture2d<float, access::sample> chroma0 [[texture(4)]],
                          texture2d<half, access::write> outputLuma [[texture(5)]],
                          texture2d<half, access::write> outputChroma [[texture(6)]],
                          sampler linear [[sampler(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5) / float2(outputLuma.get_width(), outputLuma.get_height());
    float2 fwd = flowForward.sample(linear, uv).xy;
    float2 bwd = flowBackward.sample(linear, uv).xy;
    float2 scale = float2(outputLuma.get_width(), outputLuma.get_height());
    float2 p0 = clamp(uv - 0.5 * fwd / scale, float2(0.001), float2(0.999));
    float2 p1 = clamp(uv + 0.5 * bwd / scale, float2(0.001), float2(0.999));
    float y0w = luma0.sample(linear, p0).r;
    float y1w = luma1.sample(linear, p1).r;
    float2 backAtForward = flowBackward.sample(
        linear, clamp(uv + fwd / scale, float2(0.001), float2(0.999))).xy;
    float consistency = length(fwd + backAtForward);
    float photo = abs(y0w - y1w);
    float edge = abs(luma0.sample(linear, clamp(uv + float2(1.0, 0.0) / scale, float2(0.001), float2(0.999))).r
                   - luma0.sample(linear, clamp(uv - float2(1.0, 0.0) / scale, float2(0.001), float2(0.999))).r)
               + abs(luma0.sample(linear, clamp(uv + float2(0.0, 1.0) / scale, float2(0.001), float2(0.999))).r
                   - luma0.sample(linear, clamp(uv - float2(0.0, 1.0) / scale, float2(0.001), float2(0.999))).r);
    float original = luma0.sample(linear, uv).r;
    float staticHud = (abs(luma1.sample(linear, uv).r - original) < 0.008) && (edge > 0.10) ? 1.0 : 0.0;
    float chosen = mix(0.5 * (y0w + y1w),
                       fabs(y0w - original) <= fabs(y1w - original) ? y0w : y1w,
                       smoothstep(1.5, 6.0, consistency) * 0.8);
    chosen = mix(chosen, original, staticHud);
    outputLuma.write(half(chosen), gid);
    outputChroma.write(half4(chroma0.sample(linear, uv)), gid / 2);
}
"""
guard let library = try? device.makeLibrary(source: shaderSource, options: nil),
      let downPipeline = try? device.makeComputePipelineState(function: library.makeFunction(name: "downsample_luma")!),
      let warpPipeline = try? device.makeComputePipelineState(function: library.makeFunction(name: "warp_midpoint")!) else {
    fail("shader compile failed")
}

func metalTexture(_ pixelBuffer: CVPixelBuffer, format: MTLPixelFormat,
                  width: Int, height: Int, plane: Int) -> MTLTexture? {
    var texture: CVMetalTexture?
    let status = CVMetalTextureCacheCreateTextureFromImage(
        kCFAllocatorDefault, textureCache, pixelBuffer, nil,
        format, width, height, plane, &texture)
    guard status == kCVReturnSuccess, let texture else { return nil }
    return CVMetalTextureGetTexture(texture)
}

func encodeDownsample(_ commandBuffer: MTLCommandBuffer,
                      input: CVPixelBuffer, output: CVPixelBuffer) -> Bool {
    guard let luma = metalTexture(input, format: .r8Unorm, width: 1920, height: 1080, plane: 0),
          let dst = metalTexture(output, format: .rgba16Float,
                                 width: options.width, height: options.height, plane: 0),
          let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
    encoder.setComputePipelineState(downPipeline)
    encoder.setTexture(luma, index: 0)
    encoder.setTexture(dst, index: 1)
    let threads = MTLSize(width: 8, height: 8, depth: 1)
    let groups = MTLSize(width: (options.width + 7) / 8,
                         height: (options.height + 7) / 8, depth: 1)
    encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
    encoder.endEncoding()
    return true
}

func encodeWarp(_ commandBuffer: MTLCommandBuffer,
                luma0: CVPixelBuffer, luma1: CVPixelBuffer,
                forward: CVPixelBuffer, backward: CVPixelBuffer,
                output: CVPixelBuffer) -> Bool {
    guard let y0 = metalTexture(luma0, format: .r8Unorm, width: 1920, height: 1080, plane: 0),
          let y1 = metalTexture(luma1, format: .r8Unorm, width: 1920, height: 1080, plane: 0),
          let ff = metalTexture(forward, format: .rg16Float,
                                width: flowWidth, height: flowHeight, plane: 0),
          let bf = metalTexture(backward, format: .rg16Float,
                                width: flowWidth, height: flowHeight, plane: 0),
          let c0 = metalTexture(luma0, format: .rg8Unorm, width: 960, height: 540, plane: 1),
          let outY = metalTexture(output, format: .r8Unorm, width: 1920, height: 1080, plane: 0),
          let outC = metalTexture(output, format: .rg8Unorm, width: 960, height: 540, plane: 1),
          let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
    encoder.setComputePipelineState(warpPipeline)
    encoder.setTexture(y0, index: 0)
    encoder.setTexture(y1, index: 1)
    encoder.setTexture(ff, index: 2)
    encoder.setTexture(bf, index: 3)
    encoder.setTexture(c0, index: 4)
    encoder.setTexture(outY, index: 5)
    encoder.setTexture(outC, index: 6)
    let threads = MTLSize(width: 8, height: 8, depth: 1)
    let groups = MTLSize(width: 240, height: 135, depth: 1)
    encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
    encoder.endEncoding()
    return true
}

let processor = VTFrameProcessor()
do { try processor.startSession(configuration: config) } catch { fail("startSession failed: \(error)") }
defer { processor.endSession() }

let sourceBuffers = (0..<4).map { buffer(from: sourcePool, label: "source-\($0)") }
let forwardBuffers = (0..<4).map { buffer(from: flowPool, label: "forward-\($0)") }
let backwardBuffers = (0..<4).map { buffer(from: flowPool, label: "backward-\($0)") }
let outputBuffers = (0..<4).map { buffer(from: outputPool, label: "output-\($0)") }
let semaphore = DispatchSemaphore(value: 0)
var timings: [Double] = []
var downsampleTimings: [Double] = []
var flowTimings: [Double] = []
var warpTimings: [Double] = []
var errorCount = 0
let total = options.warmup + options.iterations
let emitURL = options.emitFrames.map { URL(fileURLWithPath: $0, isDirectory: true) }
if let emitURL { try? FileManager.default.createDirectory(at: emitURL, withIntermediateDirectories: true) }

for frameNumber in 0..<total {
    let index = frameNumber % 30
    let nextIndex = (index + 1) % 30
    let slot = frameNumber % sourceBuffers.count
    let source0 = sourceBuffers[slot]
    let source1 = sourceBuffers[(slot + 1) % sourceBuffers.count]
    let forward = forwardBuffers[slot]
    let backward = backwardBuffers[slot]
    let output = outputBuffers[slot]

    let started = CFAbsoluteTimeGetCurrent()
    guard let downCommand = commandQueue.makeCommandBuffer(),
          encodeDownsample(downCommand, input: inputFrames[index], output: source0),
          encodeDownsample(downCommand, input: inputFrames[nextIndex], output: source1) else {
        errorCount += 1; continue
    }
    downCommand.commit()
    downCommand.waitUntilCompleted()
    let downsampleMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
    if downCommand.status != .completed { errorCount += 1; continue }

    let pts0 = CMTime(value: Int64(frameNumber), timescale: 600)
    let pts1 = CMTime(value: Int64(frameNumber + 1), timescale: 600)
    guard let frame0 = VTFrameProcessorFrame(buffer: source0, presentationTimeStamp: pts0),
          let frame1 = VTFrameProcessorFrame(buffer: source1, presentationTimeStamp: pts1),
          let flow = VTFrameProcessorOpticalFlow(forwardFlow: forward, backwardFlow: backward),
          let parameters = VTOpticalFlowParameters(
              sourceFrame: frame0, nextFrame: frame1,
              submissionMode: .sequential, destinationOpticalFlow: flow),
          let flowCommand = commandQueue.makeCommandBuffer() else {
        errorCount += 1; continue
    }
    processor.process(with: flowCommand, parameters: parameters)
    let flowStarted = CFAbsoluteTimeGetCurrent()
    flowCommand.commit()
    flowCommand.waitUntilCompleted()
    let flowMs = (CFAbsoluteTimeGetCurrent() - flowStarted) * 1000
    if flowCommand.status != .completed { errorCount += 1; continue }

    guard let warpCommand = commandQueue.makeCommandBuffer(),
          encodeWarp(warpCommand, luma0: inputFrames[index], luma1: inputFrames[nextIndex],
                     forward: forward, backward: backward, output: output) else {
        errorCount += 1; continue
    }
    let warpStarted = CFAbsoluteTimeGetCurrent()
    warpCommand.commit()
    warpCommand.waitUntilCompleted()
    let warpMs = (CFAbsoluteTimeGetCurrent() - warpStarted) * 1000
    if warpCommand.status != .completed { errorCount += 1; continue }

    let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000
    if frameNumber >= options.warmup {
        timings.append(elapsed)
        downsampleTimings.append(downsampleMs)
        flowTimings.append(flowMs)
        warpTimings.append(warpMs)
        if let emitURL { write420(output, to: emitURL, index: frameNumber - options.warmup) }
    }
    _ = semaphore
}

let result: [String: Any] = [
    "width": options.width,
    "height": options.height,
    "quality": options.quality,
    "flowWidth": flowWidth,
    "flowHeight": flowHeight,
    "warmup": options.warmup,
    "iterations": options.iterations,
    "errorCount": errorCount,
    "sourceAttributes": normalizedDictionary(sourceAttributes),
    "flowAttributes": normalizedDictionary(flowAttributes),
    "timingsMs": timings,
    "downsampleP50Ms": percentile(downsampleTimings, 0.5),
    "downsampleP95Ms": percentile(downsampleTimings, 0.95),
    "flowP50Ms": percentile(flowTimings, 0.5),
    "flowP95Ms": percentile(flowTimings, 0.95),
    "warpP50Ms": percentile(warpTimings, 0.5),
    "warpP95Ms": percentile(warpTimings, 0.95),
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

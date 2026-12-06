import CoreMedia
import CoreVideo
import Foundation
import Metal
import VideoToolbox

/// High-buffer Path B probe: Apple 1080p VTFRC throughput and capability.
/// AI-only diagnostic; no App runtime code is changed.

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
    var pipeline = 1
    var quality = "normal"
    var renderLoad = 0
    var warmup = 20
    var iterations = 300
    var submission = "sequential"
    var emitFrames: String?

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        while let arg = it.next() {
            switch arg {
            case "--fixtures": fixtures = it.next() ?? fixtures
            case "--pipeline": pipeline = Int(it.next() ?? "") ?? pipeline
            case "--quality": quality = it.next() ?? quality
            case "--render-load": renderLoad = Int(it.next() ?? "") ?? renderLoad
            case "--warmup": warmup = Int(it.next() ?? "") ?? warmup
            case "--iterations": iterations = Int(it.next() ?? "") ?? iterations
            case "--submission": submission = it.next() ?? submission
            case "--emit-frames": emitFrames = it.next()
            default:
                FileHandle.standardError.write("unknown option \(arg)\n".data(using: .utf8)!)
            }
        }
    }
}

final class Lane {
    let processor: VTFrameProcessor
    let sourceBuffers: [CVPixelBuffer]
    let destinationBuffers: [CVPixelBuffer]
    let semaphore = DispatchSemaphore(value: 0)
    var busy = false

    init(processor: VTFrameProcessor,
         sourceBuffers: [CVPixelBuffer],
         destinationBuffers: [CVPixelBuffer]) {
        self.processor = processor
        self.sourceBuffers = sourceBuffers
        self.destinationBuffers = destinationBuffers
    }
}

final class RenderLoadState {
    let lock = NSLock()
    let group = DispatchGroup()
    var active = true
    var timings: [Double] = []
    var dispatchTimes: [CFTimeInterval] = []
    var errors = 0

    func isActive() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return active
    }

    func stop() {
        lock.lock(); active = false; lock.unlock()
    }

    func add(dispatchAt: CFTimeInterval, durationMs: Double, error: Bool) {
        lock.lock()
        timings.append(durationMs)
        dispatchTimes.append(dispatchAt)
        if error { errors += 1 }
        lock.unlock()
    }

    func snapshot() -> ([Double], [Double], Int) {
        lock.lock(); defer { lock.unlock() }
        return (timings, dispatchTimes, errors)
    }
}

final class ProbeMetrics {
    let lock = NSLock()
    var completionTimes: [CFTimeInterval] = []
    var frameTimings: [Double] = []
    var errorCount = 0

    func record(error: Bool, durationMs: Double?, completed: CFTimeInterval?) {
        lock.lock()
        if error { errorCount += 1 }
        if let durationMs, let completed {
            frameTimings.append(durationMs)
            completionTimes.append(completed)
        }
        lock.unlock()
    }

    func snapshot() -> (Int, [Double], [CFTimeInterval]) {
        lock.lock(); defer { lock.unlock() }
        return (errorCount, frameTimings, completionTimes.sorted())
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("vt-frc-throughput: \(message)\n".data(using: .utf8)!)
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
    if let array = value as? [Any] { return array.map { normalized($0) } }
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

func resolvedAttributes(_ attributes: [String: Any]) -> [String: Any] {
    var resolved: CFDictionary?
    let status = CVPixelBufferCreateResolvedAttributesDictionary(
        kCFAllocatorDefault, [attributes as CFDictionary] as CFArray, &resolved)
    guard status == kCVReturnSuccess, let resolved else { fail("attribute resolve failed \(status)") }
    return resolved as? [String: Any] ?? attributes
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
    let aux: [String: Any] = [kCVPixelBufferPoolAllocationThresholdKey as String: 32]
    let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
        kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let pixelBuffer else { fail("\(label) buffer failed \(status)") }
    return pixelBuffer
}

let colorKeys: [CFString] = [
    kCVImageBufferYCbCrMatrixKey,
    kCVImageBufferTransferFunctionKey,
    kCVImageBufferColorPrimariesKey,
    kCVImageBufferChromaLocationTopFieldKey,
]

func setAttachments(_ pixelBuffer: CVPixelBuffer) {
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey,
                          kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey,
                          kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey,
                          kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferChromaLocationTopFieldKey,
                          kCVImageBufferChromaLocation_Left, .shouldPropagate)
}

func copyAttachments(from source: CVPixelBuffer, to destination: CVPixelBuffer) {
    for key in colorKeys {
        if let value = CVBufferCopyAttachment(source, key, nil) {
            CVBufferSetAttachment(destination, key, value, .shouldPropagate)
        }
    }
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
    var output: CVPixelBuffer?
    let attributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: 1920,
        kCVPixelBufferHeightKey as String: 1080,
    ]
    let createStatus = CVPixelBufferCreate(kCFAllocatorDefault, 1920, 1080,
                                           kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                           attributes as CFDictionary, &output)
    guard createStatus == kCVReturnSuccess, let output else { return }
    setAttachments(output)
    let transferStatus = VTPixelTransferSessionTransferImage(transferSession,
                                                             from: pixelBuffer, to: output)
    guard transferStatus == noErr else { return }
    CVPixelBufferLockBaseAddress(output, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
    guard let y = CVPixelBufferGetBaseAddressOfPlane(output, 0),
          let c = CVPixelBufferGetBaseAddressOfPlane(output, 1) else { return }
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(output, 0)
    let cStride = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
    let yData = Data(bytes: y, count: yStride * 1080)
    let cData = Data(bytes: c, count: cStride * 540)
    try? yData.write(to: directory.appendingPathComponent(String(format: "frame-%03d-y.bin", index)))
    try? cData.write(to: directory.appendingPathComponent(String(format: "frame-%03d-c.bin", index)))
}

func make420Buffer(from data: Data, meta: FixtureMeta) -> CVPixelBuffer? {
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, meta.width, meta.height,
                                     kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                     nil, &pixelBuffer)
    guard status == kCVReturnSuccess, let pixelBuffer, fill420(pixelBuffer, from: data, meta: meta) else {
        return nil
    }
    setAttachments(pixelBuffer)
    return pixelBuffer
}

let transferSession: VTPixelTransferSession = {
    var session: VTPixelTransferSession?
    let status = VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault,
                                              pixelTransferSessionOut: &session)
    guard status == noErr, let session else { fail("pixel transfer session failed \(status)") }
    return session
}()

func fillSource(_ pixelBuffer: CVPixelBuffer, from data: Data, meta: FixtureMeta) -> Bool {
    guard let source420 = make420Buffer(from: data, meta: meta) else { return false }
    let status = VTPixelTransferSessionTransferImage(transferSession, from: source420, to: pixelBuffer)
    return status == noErr
}

let options = Options(CommandLine.arguments)
guard [1, 2].contains(options.pipeline) else { fail("--pipeline must be 1 or 2") }
guard ["normal", "quality"].contains(options.quality) else { fail("--quality must be normal or quality") }
guard ["random", "sequential", "sequentialUnchanged"].contains(options.submission) else {
    fail("--submission must be random, sequential, or sequentialUnchanged")
}

let fixturesURL = URL(fileURLWithPath: options.fixtures, isDirectory: true)
guard let metaData = try? Data(contentsOf: fixturesURL.appendingPathComponent("meta.json")),
      let meta = try? JSONDecoder().decode(FixtureMeta.self, from: metaData) else {
    fail("cannot read fixture meta")
}
guard meta.width == 1920, meta.height == 1080, meta.frames >= 30 else { fail("fixtures must be 1080p") }

var rawFrames: [Data] = []
for index in 0..<30 {
    guard let data = try? Data(contentsOf: fixturesURL.appendingPathComponent(
        String(format: meta.filePattern, index))) else { fail("cannot read fixture \(index)") }
    rawFrames.append(data)
}

guard VTFrameRateConversionConfiguration.isSupported else { fail("VTFRC unsupported") }
let revision = VTFrameRateConversionConfiguration.Revision(
    rawValue: VTFrameRateConversionConfiguration.defaultRevision.rawValue)!
let qualityValue: VTFrameRateConversionConfiguration.QualityPrioritization =
    options.quality == "quality" ? .quality : .normal
guard let config = VTFrameRateConversionConfiguration(
    frameWidth: 1920, frameHeight: 1080, usePrecomputedFlow: false,
    qualityPrioritization: qualityValue, revision: revision) else {
    fail("configuration failed")
}
let sourceAttributes = resolvedAttributes(config.sourcePixelBufferAttributes)
let destinationAttributes = resolvedAttributes(config.destinationPixelBufferAttributes)

var lanes: [Lane] = []
for laneIndex in 0..<options.pipeline {
    let laneConfig = VTFrameRateConversionConfiguration(
        frameWidth: 1920, frameHeight: 1080, usePrecomputedFlow: false,
        qualityPrioritization: qualityValue, revision: revision)!
    let processor = VTFrameProcessor()
    do { try processor.startSession(configuration: laneConfig) } catch {
        fail("lane \(laneIndex) startSession failed: \(error)")
    }
    let sourcePool = makePool(sourceAttributes, label: "source-\(laneIndex)", minimum: 32)
    let destinationPool = makePool(destinationAttributes, label: "destination-\(laneIndex)", minimum: 8)
    let sourceBuffers = (0..<30).map { index -> CVPixelBuffer in
        let pixelBuffer = buffer(from: sourcePool, label: "source-\(laneIndex)-\(index)")
        guard fillSource(pixelBuffer, from: rawFrames[index], meta: meta) else { fail("source fill failed") }
        setAttachments(pixelBuffer)
        return pixelBuffer
    }
    let destinationBuffers = (0..<8).map { index -> CVPixelBuffer in
        let pixelBuffer = buffer(from: destinationPool, label: "destination-\(laneIndex)-\(index)")
        setAttachments(pixelBuffer)
        return pixelBuffer
    }
    lanes.append(Lane(processor: processor,
                      sourceBuffers: sourceBuffers,
                      destinationBuffers: destinationBuffers))
}
defer { lanes.forEach { $0.processor.endSession() } }

guard let renderDevice = MTLCreateSystemDefaultDevice(),
      let renderQueue = renderDevice.makeCommandQueue() else { fail("Metal setup failed") }
let renderShader = """
#include <metal_stdlib>
using namespace metal;
kernel void render_touch(texture2d<half, access::write> output [[texture(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    half x = half(gid.x & 1023) / 1024.0h;
    half y = half(gid.y & 1023) / 1024.0h;
    output.write(half4(x, y, x + y, 1.0h), gid);
}
"""
guard let renderLibrary = try? renderDevice.makeLibrary(source: renderShader, options: nil),
      let renderFunction = renderLibrary.makeFunction(name: "render_touch"),
      let renderPipeline = try? renderDevice.makeComputePipelineState(function: renderFunction) else {
    fail("render shader failed")
}
let renderTextureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: .rgba16Float, width: 1920, height: 1080, mipmapped: false)
renderTextureDescriptor.usage = [.shaderRead, .shaderWrite]
renderTextureDescriptor.storageMode = .private
guard let renderTexture = renderDevice.makeTexture(descriptor: renderTextureDescriptor) else {
    fail("render texture failed")
}

let renderState = RenderLoadState()
if options.renderLoad == 1 {
    renderState.group.enter()
    DispatchQueue.global(qos: .userInteractive).async {
        defer { renderState.group.leave() }
        let interval = 1.0 / 120.0
        var next = CFAbsoluteTimeGetCurrent() + interval
        while renderState.isActive() {
            let dispatchAt = CFAbsoluteTimeGetCurrent()
            let now = dispatchAt
            if now < next { Thread.sleep(forTimeInterval: next - now) }
            if next < now - interval { next = now }
            next += interval
            let started = CFAbsoluteTimeGetCurrent()
            var hadError = false
            if let commandBuffer = renderQueue.makeCommandBuffer(),
               let encoder = commandBuffer.makeComputeCommandEncoder() {
                encoder.setComputePipelineState(renderPipeline)
                encoder.setTexture(renderTexture, index: 0)
                encoder.dispatchThreadgroups(MTLSize(width: 240, height: 135, depth: 1),
                                             threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                encoder.endEncoding()
                commandBuffer.commit()
                commandBuffer.waitUntilCompleted()
                hadError = commandBuffer.status != .completed
            } else {
                hadError = true
            }
            renderState.add(dispatchAt: dispatchAt,
                            durationMs: (CFAbsoluteTimeGetCurrent() - started) * 1000,
                            error: hadError)
        }
    }
}

let metrics = ProbeMetrics()
let total = options.warmup + options.iterations
var timedStart: CFTimeInterval = 0
var timedEnd: CFTimeInterval = 0
let emitURL: URL? = options.emitFrames.map { URL(fileURLWithPath: $0, isDirectory: true) }
if let emitURL { try? FileManager.default.createDirectory(at: emitURL, withIntermediateDirectories: true) }
func waitForAllLanes() {
    for lane in lanes where lane.busy {
        lane.semaphore.wait()
        lane.busy = false
    }
}

for frameNumber in 0..<total {
    if frameNumber == options.warmup {
        waitForAllLanes()
        timedStart = CFAbsoluteTimeGetCurrent()
    }
    let lane = lanes[frameNumber % lanes.count]
    if lane.busy {
        lane.semaphore.wait()
        lane.busy = false
    }

    let sourceIndex = frameNumber % 30
    let nextIndex = (sourceIndex + 1) % 30
    let source = lane.sourceBuffers[sourceIndex]
    let next = lane.sourceBuffers[nextIndex]
    let destination = lane.destinationBuffers[(frameNumber / lanes.count) % lane.destinationBuffers.count]
    copyAttachments(from: source, to: destination)

    let sourcePTS = CMTime(value: Int64(frameNumber), timescale: 600)
    let nextPTS = CMTime(value: Int64(frameNumber + 1), timescale: 600)
    let destinationPTS = CMTime(value: Int64(2 * frameNumber + 1), timescale: 1200)
    let submissionMode: VTFrameRateConversionParameters.SubmissionMode =
        options.submission == "random" ? .random
        : options.submission == "sequentialUnchanged" ? .sequentialReferencesUnchanged
        : .sequential
    guard let sourceFrame = VTFrameProcessorFrame(buffer: source, presentationTimeStamp: sourcePTS),
          let nextFrame = VTFrameProcessorFrame(buffer: next, presentationTimeStamp: nextPTS),
          let destinationFrame = VTFrameProcessorFrame(buffer: destination,
                                                      presentationTimeStamp: destinationPTS),
          let parameters = VTFrameRateConversionParameters(
              sourceFrame: sourceFrame, nextFrame: nextFrame, opticalFlow: nil,
              interpolationPhase: [0.5], submissionMode: submissionMode,
              destinationFrames: [destinationFrame]) else {
        metrics.record(error: true, durationMs: nil, completed: nil)
        continue
    }

    let started = CFAbsoluteTimeGetCurrent()
    let shouldRecord = frameNumber >= options.warmup
    lane.busy = true
    lane.processor.process(parameters: parameters) { _, error in
        let completed = CFAbsoluteTimeGetCurrent()
        metrics.record(error: error != nil,
                       durationMs: shouldRecord ? (completed - started) * 1000 : nil,
                       completed: shouldRecord ? completed : nil)
        if let emitURL, error == nil, shouldRecord {
            write420(destination, to: emitURL, index: frameNumber - options.warmup)
        }
        lane.semaphore.signal()
    }
}

waitForAllLanes()
timedEnd = CFAbsoluteTimeGetCurrent()
if options.renderLoad == 1 {
    renderState.stop()
    renderState.group.wait()
}
let renderSnapshot = renderState.snapshot()
let metricsSnapshot = metrics.snapshot()
let finalErrorCount = metricsSnapshot.0 + renderSnapshot.2
let finalFrameTimings = metricsSnapshot.1
let finalCompletionTimes = metricsSnapshot.2
var renderIntervals: [Double] = []
if renderSnapshot.1.count > 1 {
    for index in 1..<renderSnapshot.1.count {
        renderIntervals.append((renderSnapshot.1[index] - renderSnapshot.1[index - 1]) * 1000)
    }
}
var completionIntervals: [Double] = []
if finalCompletionTimes.count > 1 {
    for index in 1..<finalCompletionTimes.count {
        completionIntervals.append((finalCompletionTimes[index] - finalCompletionTimes[index - 1]) * 1000)
    }
}
let elapsedWallMs = (timedEnd - timedStart) * 1000
let throughputMsPerFrame = elapsedWallMs / Double(max(1, options.iterations))

let result: [String: Any] = [
    "pipeline": options.pipeline,
    "quality": options.quality,
    "renderLoad": options.renderLoad,
    "warmup": options.warmup,
    "iterations": options.iterations,
    "submission": options.submission,
    "isSupported": VTFrameRateConversionConfiguration.isSupported,
    "supportedRevisions": VTFrameRateConversionConfiguration.supportedRevisions.map {
        normalized($0)
    },
    "defaultRevision": VTFrameRateConversionConfiguration.defaultRevision.rawValue,
    "supportedPixelFormats": config.supportedPixelFormats.map { NSNumber(value: $0) },
    "errorCount": finalErrorCount,
    "elapsedWallMs": elapsedWallMs,
    "throughputMsPerFrame": throughputMsPerFrame,
    "outputFps": 1000.0 / throughputMsPerFrame,
    "completionP50Ms": percentile(completionIntervals, 0.5),
    "completionP95Ms": percentile(completionIntervals, 0.95),
    "completionP99Ms": percentile(completionIntervals, 0.99),
    "frameP50Ms": percentile(finalFrameTimings, 0.5),
    "frameP95Ms": percentile(finalFrameTimings, 0.95),
    "renderP50Ms": percentile(renderSnapshot.0, 0.5),
    "renderP95Ms": percentile(renderSnapshot.0, 0.95),
    "renderIntervalP50Ms": percentile(renderIntervals, 0.5),
    "renderIntervalP95Ms": percentile(renderIntervals, 0.95),
    "sourceAttributes": normalizedDictionary(sourceAttributes),
    "destinationAttributes": normalizedDictionary(destinationAttributes),
    "timingsMs": finalFrameTimings,
    "completionIntervalsMs": completionIntervals,
    "renderTimingsMs": renderSnapshot.0,
    "renderIntervalsMs": renderIntervals,
]
guard JSONSerialization.isValidJSONObject(result),
      let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) else {
    fail("cannot encode result")
}
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write("\n".data(using: .utf8)!)

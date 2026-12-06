import CoreMedia
import CoreVideo
import Foundation
import Metal
import VideoToolbox

/// Isolated VideoToolbox low-latency frame-interpolation benchmark.
/// This file is an AI-only diagnostic script; it is not part of the app target.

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
    var width = 1920
    var height = 1080
    var api = "completion"
    var sourceMode = "resolved"
    var queue = "main"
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
            case "--api": api = it.next() ?? api
            case "--source": sourceMode = it.next() ?? sourceMode
            case "--queue": queue = it.next() ?? queue
            case "--warmup": warmup = Int(it.next() ?? "") ?? warmup
            case "--iterations": iterations = Int(it.next() ?? "") ?? iterations
            case "--emit-frames": emitFrames = it.next()
            default:
                FileHandle.standardError.write("unknown option \(arg)\n".data(using: .utf8)!)
            }
        }
    }
}

func normalized(_ value: Any?) -> Any {
    guard let value else { return NSNull() }
    if let number = value as? NSNumber { return number }
    if let text = value as? String { return text }
    if let dict = value as? [String: Any] {
        return dict.mapValues { normalized($0) }
    }
    if let dict = value as? [CFString: Any] {
        var result: [String: Any] = [:]
        for (key, item) in dict { result[key as String] = normalized(item) }
        return result
    }
    if let array = value as? [Any] { return array.map { normalized($0) } }
    return String(describing: value)
}

func normalizedDictionary(_ dictionary: [String: Any]?) -> [String: Any] {
    guard let dictionary else { return [:] }
    var result: [String: Any] = [:]
    for (key, value) in dictionary { result[key] = normalized(value) }
    return result
}

func normalizedDictionary(_ dictionary: CFDictionary?) -> [String: Any] {
    guard let dictionary else { return [:] }
    return normalizedDictionary(dictionary as? [String: Any])
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("vt-llfi-probe: \(message)\n".data(using: .utf8)!)
    exit(2)
}

func percentile(_ values: [Double], _ fraction: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let rank = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * fraction)) - 1))
    return sorted[rank]
}

func makePool(_ attributes: [String: Any], label: String, minimum: Int = 8) -> CVPixelBufferPool? {
    var pool: CVPixelBufferPool?
    let poolAttributes: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: minimum]
    let status = CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                         poolAttributes as CFDictionary,
                                         attributes as CFDictionary,
                                         &pool)
    guard status == kCVReturnSuccess, let pool else {
        fail("\(label) pool create failed \(status)")
    }
    return pool
}

func buffer(from pool: CVPixelBufferPool, label: String) -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let aux: [String: Any] = [kCVPixelBufferPoolAllocationThresholdKey as String: 64]
    let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
        kCFAllocatorDefault, pool, aux as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let pixelBuffer else {
        fail("\(label) buffer allocation failed \(status)")
    }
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

func attachmentsMatch(_ lhs: CVPixelBuffer, _ rhs: CVPixelBuffer) -> Bool {
    for key in colorKeys {
        let left = CVBufferCopyAttachment(lhs, key, nil)
        let right = CVBufferCopyAttachment(rhs, key, nil)
        if (left == nil) != (right == nil) { return false }
        if let left, let right, !CFEqual(left, right) { return false }
    }
    return true
}

func fill(_ pixelBuffer: CVPixelBuffer, from data: Data, meta: FixtureMeta,
          width: Int, height: Int) -> Bool {
    guard CVPixelBufferGetWidth(pixelBuffer) == width,
          CVPixelBufferGetHeight(pixelBuffer) == height else { return false }
    CVPixelBufferLockBaseAddress(pixelBuffer, [])
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
    guard let yDst = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
          let cDst = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else { return false }
    let yDstStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
    let cDstStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
    let copyY = width == meta.width && height == meta.height

    data.withUnsafeBytes { raw in
        guard let src = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        if copyY {
            for y in 0..<height {
                memcpy(yDst.advanced(by: y * yDstStride),
                       src.advanced(by: y * meta.bytesPerRowY), width)
            }
        } else {
            for y in 0..<height {
                let sourceY = min(meta.heightY - 1, y * meta.heightY / height)
                let rowDst = yDst.assumingMemoryBound(to: UInt8.self).advanced(by: y * yDstStride)
                for x in 0..<width {
                    let sourceX = min(meta.width - 1, x * meta.width / width)
                    rowDst[x] = src[sourceY * meta.bytesPerRowY + sourceX]
                }
            }
        }

        let chromaRows = height / 2
        if chromaRows == meta.heightC && width == meta.width {
            for y in 0..<chromaRows {
                memcpy(cDst.advanced(by: y * cDstStride),
                       src.advanced(by: meta.heightY * meta.bytesPerRowY + y * meta.bytesPerRowC),
                       width)
            }
        } else {
            for y in 0..<chromaRows {
                let sourceY = min(meta.heightC - 1, y * meta.heightC / chromaRows)
                let rowDst = cDst.assumingMemoryBound(to: UInt8.self).advanced(by: y * cDstStride)
                for byteX in 0..<width {
                    let pair = byteX / 2
                    let sourcePair = min(meta.width / 2 - 1, pair * meta.width / width)
                    let sourceByte = sourcePair * 2 + (byteX & 1)
                    rowDst[byteX] = src[meta.heightY * meta.bytesPerRowY
                                        + sourceY * meta.bytesPerRowC + sourceByte]
                }
            }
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

func copyPlanes(from source: CVPixelBuffer, to destination: CVPixelBuffer) -> Bool {
    guard CVPixelBufferGetWidth(source) == CVPixelBufferGetWidth(destination),
          CVPixelBufferGetHeight(source) == CVPixelBufferGetHeight(destination) else { return false }
    CVPixelBufferLockBaseAddress(source, .readOnly)
    CVPixelBufferLockBaseAddress(destination, [])
    defer {
        CVPixelBufferUnlockBaseAddress(destination, [])
        CVPixelBufferUnlockBaseAddress(source, .readOnly)
    }
    for plane in 0..<2 {
        guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
              let dst = CVPixelBufferGetBaseAddressOfPlane(destination, plane) else { return false }
        let rows = plane == 0 ? CVPixelBufferGetHeight(source) : CVPixelBufferGetHeight(source) / 2
        let bytes = plane == 0 ? CVPixelBufferGetWidth(source) : CVPixelBufferGetWidth(source)
        let srcStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
        let dstStride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane)
        for row in 0..<rows {
            memcpy(dst.advanced(by: row * dstStride), src.advanced(by: row * srcStride), bytes)
        }
    }
    copyAttachments(from: source, to: destination)
    return true
}

let options = Options(CommandLine.arguments)
guard options.api == "completion" || options.api == "metal" else {
    fail("--api must be completion or metal")
}
guard ["resolved", "raw", "decoder", "copy"].contains(options.sourceMode) else {
    fail("--source must be resolved, raw, decoder, or copy")
}
guard ["main", "userInitiated", "utility"].contains(options.queue) else {
    fail("--queue must be main, userInitiated, or utility")
}

let fixturesURL = URL(fileURLWithPath: options.fixtures, isDirectory: true)
let metaURL = fixturesURL.appendingPathComponent("meta.json")
guard let metaData = try? Data(contentsOf: metaURL),
      let meta = try? JSONDecoder().decode(FixtureMeta.self, from: metaData) else {
    fail("cannot read fixture meta.json")
}
guard meta.width == 1920, meta.height == 1080, meta.frames >= 30 else {
    fail("fixtures must be 1920x1080 with at least 30 frames")
}

var rawFrames: [Data] = []
for index in 0..<30 {
    let name = String(format: meta.filePattern, index)
    let url = fixturesURL.appendingPathComponent(name)
    guard let data = try? Data(contentsOf: url) else { fail("cannot read \(url.path)") }
    guard data.count >= meta.heightY * meta.bytesPerRowY + meta.heightC * meta.bytesPerRowC else {
        fail("short fixture \(url.path)")
    }
    rawFrames.append(data)
}

guard VTLowLatencyFrameInterpolationConfiguration.isSupported else {
    fail("low-latency frame interpolation unsupported")
}
guard let config = VTLowLatencyFrameInterpolationConfiguration(
    frameWidth: options.width, frameHeight: options.height, numberOfInterpolatedFrames: 1
) else {
    fail("cannot create configuration")
}

func resolvedAttributes(_ attributes: [String: Any]) -> [String: Any] {
    var resolved: CFDictionary?
    let status = CVPixelBufferCreateResolvedAttributesDictionary(
        kCFAllocatorDefault, [attributes as CFDictionary] as CFArray, &resolved)
    guard status == kCVReturnSuccess, let resolved else {
        fail("attribute resolution failed \(status)")
    }
    return resolved as? [String: Any] ?? attributes
}

let resolvedSourceAttributes = resolvedAttributes(config.sourcePixelBufferAttributes)
let resolvedDestinationAttributes = resolvedAttributes(config.destinationPixelBufferAttributes)
var decoderSourceAttributes = resolvedSourceAttributes
decoderSourceAttributes[kCVPixelBufferBytesPerRowAlignmentKey as String] = 64

let useRawAttributes = options.sourceMode == "raw"
let sourcePoolAttributes = options.sourceMode == "decoder"
    ? decoderSourceAttributes
    : useRawAttributes ? config.sourcePixelBufferAttributes : resolvedSourceAttributes
let destinationPoolAttributes = useRawAttributes
    ? config.destinationPixelBufferAttributes : resolvedDestinationAttributes
let sourcePool = makePool(sourcePoolAttributes, label: "source", minimum: 64)!
let destinationPool = makePool(destinationPoolAttributes, label: "destination", minimum: 8)!
let decoderPool = options.sourceMode == "copy"
    ? makePool(decoderSourceAttributes, label: "decoder", minimum: 8) : nil

var sourceBuffers: [CVPixelBuffer] = []
for index in 0..<30 {
    let buffer = buffer(from: sourcePool, label: "source \(index)")
    guard fill(buffer, from: rawFrames[index], meta: meta,
               width: options.width, height: options.height) else {
        fail("source fill failed \(index)")
    }
    setAttachments(buffer)
    sourceBuffers.append(buffer)
}

var destinationBuffers: [CVPixelBuffer] = []
for index in 0..<4 {
    let buffer = buffer(from: destinationPool, label: "destination \(index)")
    setAttachments(buffer)
    destinationBuffers.append(buffer)
}

var decoderBuffers: [CVPixelBuffer] = []
if let decoderPool {
    for index in 0..<30 {
        let buffer = buffer(from: decoderPool, label: "decoder \(index)")
        guard fill(buffer, from: rawFrames[index], meta: meta,
                   width: options.width, height: options.height) else {
            fail("decoder fill failed \(index)")
        }
        setAttachments(buffer)
        decoderBuffers.append(buffer)
    }
}

let processor = VTFrameProcessor()
do {
    try processor.startSession(configuration: config)
} catch {
    fail("startSession failed: \(error)")
}
defer { processor.endSession() }

let metalQueue = options.api == "metal" ? MTLCreateSystemDefaultDevice()?.makeCommandQueue() : nil
guard options.api != "metal" || metalQueue != nil else { fail("no Metal device") }

let emitURL = options.emitFrames.map { URL(fileURLWithPath: $0, isDirectory: true) }
if let emitURL { try? FileManager.default.createDirectory(at: emitURL, withIntermediateDirectories: true) }

var timings: [Double] = []
var encodeTimings: [Double] = []
var copyTimings: [Double] = []
var errorCount = 0
let total = options.warmup + options.iterations
let semaphore = DispatchSemaphore(value: 0)

let probeQueue = DispatchQueue(label: "vt-llfi-probe.loop",
                               qos: options.queue == "userInitiated" ? .userInitiated
                                    : options.queue == "utility" ? .utility : .default)
probeQueue.sync {
for frameNumber in 0..<total {
    let index = frameNumber % sourceBuffers.count
    let previousIndex = (index + sourceBuffers.count - 1) % sourceBuffers.count

    var source = sourceBuffers[index]
    if options.sourceMode == "copy" {
        guard let decoderPool, index < decoderBuffers.count else { fail("missing decoder buffer") }
        let scratch = buffer(from: decoderPool, label: "copy scratch")
        guard copyPlanes(from: decoderBuffers[index], to: scratch) else { fail("decoder copy failed") }
        let copied = buffer(from: sourcePool, label: "copy target")
        let startedCopy = CFAbsoluteTimeGetCurrent()
        guard copyPlanes(from: scratch, to: copied) else { fail("standard copy failed") }
        copyTimings.append((CFAbsoluteTimeGetCurrent() - startedCopy) * 1000)
        source = copied
    }

    let previous = sourceBuffers[previousIndex]
    let destination = destinationBuffers[frameNumber % destinationBuffers.count]
    copyAttachments(from: source, to: destination)

    let sourcePTS = CMTime(value: Int64(frameNumber), timescale: 600)
    let previousPTS = CMTime(value: Int64(frameNumber - 1), timescale: 600)
    let destinationPTS = CMTime(value: Int64(2 * frameNumber - 1), timescale: 1200)
    guard let sourceFrame = VTFrameProcessorFrame(buffer: source, presentationTimeStamp: sourcePTS),
          let previousFrame = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: previousPTS),
          let destinationFrame = VTFrameProcessorFrame(buffer: destination,
                                                      presentationTimeStamp: destinationPTS),
          let parameters = VTLowLatencyFrameInterpolationParameters(
              sourceFrame: sourceFrame, previousFrame: previousFrame,
              interpolationPhase: [0.5], destinationFrames: [destinationFrame]) else {
        errorCount += 1
        continue
    }

    let started = CFAbsoluteTimeGetCurrent()
    if options.api == "completion" {
        var callbackError: NSError?
        processor.process(parameters: parameters) { _, error in
            callbackError = error as NSError?
            semaphore.signal()
        }
        semaphore.wait()
        if callbackError != nil { errorCount += 1 }
        if frameNumber >= options.warmup {
            timings.append((CFAbsoluteTimeGetCurrent() - started) * 1000)
            if let emitURL { write420(destination, to: emitURL, index: frameNumber - options.warmup) }
        }
    } else {
        guard let metalQueue else { fail("missing Metal queue") }
        let commandBuffer = metalQueue.makeCommandBuffer()!
        processor.process(with: commandBuffer, parameters: parameters)
        let encoded = CFAbsoluteTimeGetCurrent()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if commandBuffer.status != .completed || commandBuffer.error != nil { errorCount += 1 }
        if frameNumber >= options.warmup {
            encodeTimings.append((encoded - started) * 1000)
            timings.append((CFAbsoluteTimeGetCurrent() - started) * 1000)
            if let emitURL { write420(destination, to: emitURL, index: frameNumber - options.warmup) }
        }
    }
}
}

let result: [String: Any] = [
    "width": options.width,
    "height": options.height,
    "api": options.api,
    "sourceMode": options.sourceMode,
    "warmup": options.warmup,
    "iterations": options.iterations,
    "errorCount": errorCount,
    "sourceAttributes": normalizedDictionary(config.sourcePixelBufferAttributes),
    "destinationAttributes": normalizedDictionary(config.destinationPixelBufferAttributes),
    "resolvedSourceAttributes": normalizedDictionary(resolvedSourceAttributes),
    "resolvedDestinationAttributes": normalizedDictionary(resolvedDestinationAttributes),
    "sourcePoolAttributes": normalizedDictionary(CVPixelBufferPoolGetPixelBufferAttributes(sourcePool)),
    "destinationPoolAttributes": normalizedDictionary(
        CVPixelBufferPoolGetPixelBufferAttributes(destinationPool)),
    "attachmentsMatch": attachmentsMatch(destinationBuffers[0], sourceBuffers[0]),
    "timingsMs": timings,
    "encodeTimingsMs": encodeTimings,
    "copyTimingsMs": copyTimings,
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

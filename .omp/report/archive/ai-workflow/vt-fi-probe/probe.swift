import Foundation
import CoreMedia
import CoreVideo
import Metal
import VideoToolbox

let W = 1920, H = 1080
let inDir = URL(fileURLWithPath: "/Users/ahogek/Movies/PS5Enhancement/sdr")
let outURL = URL(fileURLWithPath: "/tmp/vt-fi-probe/fi.yuv")
let fmt = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
let attrs: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: fmt,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
    kCVPixelBufferMetalCompatibilityKey as String: true,
    kCVPixelBufferWidthKey as String: W,
    kCVPixelBufferHeightKey as String: H,
]

func makeBuffer() -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    let r = CVPixelBufferCreate(kCFAllocatorDefault, W, H, fmt, attrs as CFDictionary, &pb)
    guard r == kCVReturnSuccess, let pb else { fatalError("pixel buffer create \(r)") }
    return pb
}

func fill(_ pb: CVPixelBuffer, from raw: [UInt8]) {
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
    let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    let cStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
    raw.withUnsafeBytes { bytes in
        let src = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<H { memcpy(yBase + y * yStride, src + y * W, W) }
        for y in 0..<(H / 2) { memcpy(cBase + y * cStride, src + W * H + y * W, W) }
    }
}

func readRaw(_ name: String) -> [UInt8] {
    [UInt8](try! Data(contentsOf: inDir.appendingPathComponent(name)))
}

func writeYUV(_ pb: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    var data = Data()
    for p in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(pb, p)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, p)
        let rows = p == 0 ? H : H / 2
        for y in 0..<rows { data.append(base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self), count: W) }
    }
    try! data.write(to: outURL)
}

guard let config = VTLowLatencyFrameInterpolationConfiguration(frameWidth: W, frameHeight: H, numberOfInterpolatedFrames: 1) else {
    print("config nil"); exit(2)
}
print("supported=\(VTLowLatencyFrameInterpolationConfiguration.isSupported)")
print("frame \(config.frameWidth)x\(config.frameHeight), interpolated=\(config.numberOfInterpolatedFrames), scale=\(config.spatialScaleFactor)")
print("formats=\(config.supportedPixelFormats)")
if #available(macOS 27.0, *) {
    print("maxDimension(1)=\(String(describing: VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: 1)))")
    print("maxPixelCount(1)=\(String(describing: VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1)))")
    print("maxDimension(2)=\(String(describing: VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: 2)))")
    print("maxPixelCount(2)=\(String(describing: VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 2)))")
}

let prevPB = makeBuffer(), curPB = makeBuffer(), dstPB = makeBuffer()
fill(prevPB, from: readRaw("frame-000.yuv"))
fill(curPB, from: readRaw("frame-001.yuv"))
fill(dstPB, from: readRaw("frame-000.yuv"))
let prev = VTFrameProcessorFrame(buffer: prevPB, presentationTimeStamp: CMTime(value: 0, timescale: 600))!
let cur = VTFrameProcessorFrame(buffer: curPB, presentationTimeStamp: CMTime(value: 10, timescale: 600))!
let dst = VTFrameProcessorFrame(buffer: dstPB, presentationTimeStamp: CMTime(value: 5, timescale: 600))!

let processor = VTFrameProcessor()
do { try processor.startSession(configuration: config) } catch { print("start session failed: \(error)"); exit(3) }
print("session started")

func params() -> VTLowLatencyFrameInterpolationParameters {
    VTLowLatencyFrameInterpolationParameters(sourceFrame: cur, previousFrame: prev,
                                            interpolationPhase: [0.5], destinationFrames: [dst])!
}

func asyncRun() throws {
    let sem = DispatchSemaphore(value: 0)
    var failure: Error?
    processor.process(parameters: params()) { _, error in failure = error; sem.signal() }
    sem.wait()
    if let failure { throw failure }
}

for _ in 0..<3 { try asyncRun() }
var times: [Double] = []
for _ in 0..<30 {
    let t = CFAbsoluteTimeGetCurrent()
    try asyncRun()
    times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
}
times.sort()
print("async ms median=\(times[15]) p95=\(times[28]) min=\(times.first!) max=\(times.last!)")

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
for _ in 0..<3 {
    let cb = queue.makeCommandBuffer()!
    processor.process(with: cb, parameters: params())
    cb.commit(); cb.waitUntilCompleted()
}
var metalTimes: [Double] = []
for _ in 0..<30 {
    let cb = queue.makeCommandBuffer()!
    let t = CFAbsoluteTimeGetCurrent()
    processor.process(with: cb, parameters: params())
    cb.commit(); cb.waitUntilCompleted()
    metalTimes.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
}
metalTimes.sort()
print("metal ms median=\(metalTimes[15]) p95=\(metalTimes[28]) min=\(metalTimes.first!) max=\(metalTimes.last!)")
writeYUV(dstPB)
print("wrote \(outURL.path)")
processor.endSession()

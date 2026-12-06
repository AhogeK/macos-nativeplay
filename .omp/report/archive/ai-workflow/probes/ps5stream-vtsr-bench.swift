import Foundation
import VideoToolbox
import CoreVideo
import CoreMedia

func makeBuffer(_ w: Int, _ h: Int, attrs: [String: Any]) -> CVPixelBuffer? {
    var resolved: CFDictionary?
    CVPixelBufferCreateResolvedAttributesDictionary(kCFAllocatorDefault, [attrs] as CFArray, &resolved)
    var pb: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, w, h,
                                     kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                     resolved, &pb)
    if status != kCVReturnSuccess { print("create status", status) }
    return pb
}

let srcW = 960, srcH = 540
let dstW = 1920, dstH = 1080
func configRef(source: Bool) -> [String: Any] {
    let c = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: srcW, frameHeight: srcH, scaleFactor: 2.0)
    return source ? c.sourcePixelBufferAttributes : c.destinationPixelBufferAttributes
}
guard let src = makeBuffer(srcW, srcH, attrs: configRef(source: true)), let dst = makeBuffer(dstW, dstH, attrs: configRef(source: false)) else {
    print("buffer create failed"); exit(1)
}
let config = VTLowLatencySuperResolutionScalerConfiguration(
    frameWidth: srcW, frameHeight: srcH, scaleFactor: 2.0)
print("config", config.supportedPixelFormats, config.sourcePixelBufferAttributes)
let processor = VTFrameProcessor()
let t0 = CFAbsoluteTimeGetCurrent()
do {
    try await processor.startSession(configuration: config)
    print("session_start_ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
} catch {
    print("start failed", error); exit(1)
}
var times: [Double] = []
for i in 0..<8 {
    let pts = CMTime(value: CMTimeValue(i), timescale: 60)
    guard let sf = VTFrameProcessorFrame(buffer: src, presentationTimeStamp: pts),
          let df = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: pts) else {
        print("frame wrap failed"); break
    }
    let params = VTLowLatencySuperResolutionScalerParameters(sourceFrame: sf, destinationFrame: df)
    let t = CFAbsoluteTimeGetCurrent()
    let sem = DispatchSemaphore(value: 0)
    var processError: Error?
    processor.process(parameters: params) { _, error in
        processError = error
        sem.signal()
    }
    if sem.wait(timeout: .now() + 5) == .timedOut {
        print("process timeout"); break
    }
    if let processError {
        print("process failed", processError); break
    }
    times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
}
times.sort()
print("vtsr_ms", times.map { String(format: "%.2f", $0) })
if !times.isEmpty {
    print("vtsr_median", times[times.count/2], "min", times.first!, "max", times.last!)
}

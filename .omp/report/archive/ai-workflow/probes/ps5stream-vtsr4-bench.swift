import Foundation
import VideoToolbox
import CoreVideo
import CoreMedia

func makeBuffer(_ w: Int, _ h: Int, attrs: [String: Any]) -> CVPixelBuffer? {
    var resolved: CFDictionary?
    CVPixelBufferCreateResolvedAttributesDictionary(kCFAllocatorDefault, [attrs] as CFArray, &resolved)
    var pb: CVPixelBuffer?
    let fmt = (attrs[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value
        ?? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    let status = CVPixelBufferCreate(kCFAllocatorDefault, w, h, fmt, resolved, &pb)
    if status != kCVReturnSuccess { print("create status", status) }
    return pb
}

let srcW = 960, srcH = 540
guard let config = VTSuperResolutionScalerConfiguration(
    frameWidth: srcW, frameHeight: srcH, scaleFactor: 4,
    inputType: .video, usePrecomputedFlow: false,
    qualityPrioritization: .normal, revision: .revision1
) else { print("config nil"); exit(1) }
print("model_status", config.configurationModelStatus.rawValue, "formats", config.supportedPixelFormats)
print("src_attrs", config.sourcePixelBufferAttributes)
print("dst_attrs", config.destinationPixelBufferAttributes)
let dstW = (config.destinationPixelBufferAttributes["Width"] as? NSNumber)?.intValue ?? srcW * 4
let dstH = (config.destinationPixelBufferAttributes["Height"] as? NSNumber)?.intValue ?? srcH * 4
guard let src = makeBuffer(srcW, srcH, attrs: config.sourcePixelBufferAttributes),
      let dst = makeBuffer(dstW, dstH, attrs: config.destinationPixelBufferAttributes) else {
    print("buffer create failed"); exit(1)
}
let processor = VTFrameProcessor()
do {
    let t0 = CFAbsoluteTimeGetCurrent()
    try processor.startSession(configuration: config)
    print("session_start_ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
} catch { print("start failed", error); exit(1) }

var times: [Double] = []
for i in 0..<5 {
    let pts = CMTime(value: CMTimeValue(i), timescale: 60)
    guard let sf = VTFrameProcessorFrame(buffer: src, presentationTimeStamp: pts),
          let df = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: pts) else {
        print("frame wrap failed"); break
    }
    guard let params = VTSuperResolutionScalerParameters(
        sourceFrame: sf, previousFrame: nil, previousOutputFrame: nil, opticalFlow: nil,
        submissionMode: .sequential, destinationFrame: df
    ) else { print("params nil"); break }
    let t = CFAbsoluteTimeGetCurrent()
    let sem = DispatchSemaphore(value: 0)
    var processError: Error?
    processor.process(parameters: params) { _, error in
        processError = error
        sem.signal()
    }
    if sem.wait(timeout: .now() + 20) == .timedOut { print("timeout"); break }
    if let processError { print("process failed", processError); break }
    times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
}
times.sort()
print("vtsr4_ms", times.map { String(format: "%.1f", $0) })
if !times.isEmpty {
    print("vtsr4_median", String(format: "%.1f", times[times.count/2]))
}

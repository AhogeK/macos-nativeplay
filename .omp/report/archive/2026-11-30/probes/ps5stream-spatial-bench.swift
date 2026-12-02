import Foundation
import Metal
import MetalFX

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!

func bench(label: String, color: MTLPixelFormat, output: MTLPixelFormat,
           mode: MTLFXSpatialScalerColorProcessingMode, inW: Int, inH: Int, outW: Int, outH: Int) {
    let d = MTLFXSpatialScalerDescriptor()
    d.colorTextureFormat = color
    d.outputTextureFormat = output
    d.inputWidth = inW
    d.inputHeight = inH
    d.outputWidth = outW
    d.outputHeight = outH
    d.colorProcessingMode = mode
    guard let scaler = d.makeSpatialScaler(device: device) else {
        print(label, "scaler nil")
        return
    }
    let inDesc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: color, width: inW, height: inH, mipmapped: false)
    inDesc.usage = [.shaderRead, .renderTarget]
    inDesc.storageMode = .private
    let outDesc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: output, width: outW, height: outH, mipmapped: false)
    outDesc.usage = [.renderTarget, .shaderRead]
    outDesc.storageMode = .private
    guard let input = device.makeTexture(descriptor: inDesc),
          let dest = device.makeTexture(descriptor: outDesc) else {
        print(label, "texture nil")
        return
    }
    scaler.colorTexture = input
    scaler.outputTexture = dest
    var times: [Double] = []
    for _ in 0..<30 {
        guard let cb = queue.makeCommandBuffer() else { continue }
        scaler.encode(commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()
        if cb.gpuStartTime > 0 && cb.gpuEndTime > cb.gpuStartTime {
            times.append((cb.gpuEndTime - cb.gpuStartTime) * 1000)
        }
    }
    times.sort()
    let median = times.isEmpty ? -1 : times[times.count / 2]
    let p95 = times.isEmpty ? -1 : times[min(times.count - 1, Int(Double(times.count) * 0.95))]
    print(label, "gpu_ms median", String(format: "%.3f", median), "p95", String(format: "%.3f", p95), "n", times.count)
}

bench(label: "spatial-hdr-rgba16f", color: .rgba16Float, output: .rgba16Float,
      mode: .hdr, inW: 1920, inH: 1080, outW: 4112, outH: 2313)
bench(label: "spatial-perceptual-bgra8", color: .bgra8Unorm, output: .bgra8Unorm,
      mode: .perceptual, inW: 1920, inH: 1080, outW: 4112, outH: 2313)
bench(label: "spatial-linear-rgba16f", color: .rgba16Float, output: .rgba16Float,
      mode: .linear, inW: 1920, inH: 1080, outW: 4112, outH: 2313)

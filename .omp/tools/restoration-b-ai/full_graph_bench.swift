import Foundation
import Metal
import MetalPerformanceShadersGraph

func memoryMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return -1 }
    return Double(info.resident_size) / 1024.0 / 1024.0
}

func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return -1 }
    let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count) - 1) * p)))
    return sorted[idx]
}

func median(_ values: [Double]) -> Double { percentile(values.sorted(), 0.5) }

let args = CommandLine.arguments
guard args.count >= 4, let layers = Int(args[1]), let features = Int(args[2]), let strength = Float(args[3]) else {
    fatalError("usage: full_graph_bench <layers> <features> <strength> [iterations]")
}
let iterations = args.count >= 5 ? Int(args[4]) ?? 300 : 300

guard let mtlDevice = MTLCreateSystemDefaultDevice() else { fatalError("no Metal device") }
let queue = mtlDevice.makeCommandQueue()!
let device = MPSGraphDevice(mtlDevice: mtlDevice)
let graph = MPSGraph()

let shape: [NSNumber] = [1, 1080, 1920, 4]
let input = graph.placeholder(shape: shape, dataType: .float16, name: "rgba16f_input")

// PreRender clearfrag writes linear-light RGBA16F. Use Rec.709 luma coefficients for the
// enhancement path and preserve the original RGB/chroma by adding only a luma residual.
let channels = graph.split(input, splitSizes: [1, 1, 1, 1] as [NSNumber], axis: 3, name: "split_rgba")
let r = channels[0]
let g = channels[1]
let b = channels[2]
let a = channels[3]
let wr = graph.constant(0.2126, shape: [1, 1, 1, 1] as [NSNumber], dataType: .float16)
let wg = graph.constant(0.7152, shape: [1, 1, 1, 1] as [NSNumber], dataType: .float16)
let wb = graph.constant(0.0722, shape: [1, 1, 1, 1] as [NSNumber], dataType: .float16)
let luma = graph.addition(
    graph.addition(graph.multiplication(r, wr, name: nil), graph.multiplication(g, wg, name: nil), name: nil),
    graph.multiplication(b, wb, name: nil), name: "linear_luma")

// Lossless 2x spatial folding: [1,1080,1920,1] -> [1,540,960,4].
let folded = graph.space(toDepth2DTensor: luma, widthAxis: 2, heightAxis: 1, depthAxis: 3, blockSize: 2,
    usePixelShuffleOrder: true, name: "pixel_unshuffle")

let convDesc = MPSGraphConvolution2DOpDescriptor(
    strideInX: 1, strideInY: 1, dilationRateInX: 1, dilationRateInY: 1,
    groups: 1, paddingStyle: MPSGraphPaddingStyle(rawValue: 2)!,
    dataLayout: .NHWC, weightsLayout: .HWIO)!

var t = folded
var inputChannels: NSNumber = 4
for i in 0..<layers {
    let outputChannels = (i == layers - 1) ? 4 : features
    let weights = graph.constant(
        0.01, shape: [NSNumber(value: 3), 3, inputChannels, NSNumber(value: outputChannels)],
        dataType: .float16)
    t = graph.convolution2D(t, weights: weights, descriptor: convDesc, name: "conv_\(i)")
    if i < layers - 1 {
        t = graph.reLU(with: t, name: "relu_\(i)")
    }
    inputChannels = NSNumber(value: outputChannels)
}

// Inverse folding: [1,540,960,4] -> [1,1080,1920,1].
let residual = graph.depth(toSpace2DTensor: t, widthAxis: 2, heightAxis: 1, depthAxis: 3, blockSize: 2,
    usePixelShuffleOrder: true, name: "pixel_shuffle")

// HUD/text attenuation from a local high-contrast step: attenuate where max(3x3)-center is large.
let poolDesc = MPSGraphPooling2DOpDescriptor(
    kernelWidth: 3, kernelHeight: 3, strideInX: 1, strideInY: 1,
    paddingStyle: MPSGraphPaddingStyle(rawValue: 2)!, dataLayout: .NHWC)!
let localMax = graph.maxPooling2D(withSourceTensor: luma, descriptor: poolDesc, name: "local_max")
let edgeStep = graph.subtraction(localMax, luma, name: "edge_step")
let low = graph.constant(0.04, shape: [1, 1, 1, 1] as [NSNumber], dataType: .float16)
let high = graph.constant(0.25, shape: [1, 1, 1, 1] as [NSNumber], dataType: .float16)
let zero = graph.constant(0.0, shape: [1, 1, 1, 1] as [NSNumber], dataType: .float16)
let one = graph.constant(1.0, shape: [1, 1, 1, 1] as [NSNumber], dataType: .float16)
let gate = graph.clamp(graph.subtraction(edgeStep, low, name: nil), min: zero, max: high, name: "hud_gate")
let atten = graph.subtraction(one, gate, name: "hud_attenuation")

let strengthTensor = graph.constant(Double(strength), shape: [1, 1, 1, 1] as [NSNumber], dataType: .float16)
let weighted = graph.multiplication(residual, strengthTensor, name: "strength")
let delta = graph.multiplication(weighted, atten, name: "masked_delta")

let outR = graph.addition(r, delta, name: "out_r")
let outG = graph.addition(g, delta, name: "out_g")
let outB = graph.addition(b, delta, name: "out_b")
let output = graph.concatTensors([outR, outG, outB, a], dimension: 3, name: "rgba16f_output")

let executable = graph.compile(
    with: device,
    feeds: [input: MPSGraphShapedType(shape: shape, dataType: .float16)],
    targetTensors: [output],
    targetOperations: nil,
    compilationDescriptor: nil)

let byteCount = 1080 * 1920 * 4 * MemoryLayout<UInt16>.size
let srcData = MPSGraphTensorData(
    device: device, data: Data(repeating: 0, count: byteCount), shape: shape, dataType: .float16)

for _ in 0..<20 {
    _ = executable.run(with: queue, inputs: [srcData], results: nil, executionDescriptor: nil)
}

var samples: [Double] = []
samples.reserveCapacity(iterations)
let startMemory = memoryMB()
for i in 0..<iterations {
    let start = DispatchTime.now().uptimeNanoseconds
    _ = executable.run(with: queue, inputs: [srcData], results: nil, executionDescriptor: nil)
    let end = DispatchTime.now().uptimeNanoseconds
    samples.append(Double(end - start) / 1e6)
    if i % 50 == 0 {
        autoreleasepool {}
    }
}
let endMemory = memoryMB()
let first = Array(samples.prefix(50))
let last = Array(samples.suffix(50))
let all = samples.sorted()
let thermal = ProcessInfo.processInfo.thermalState.rawValue

print("""
{"backend":"mpsgraph_gpu","layers":\(layers),"features":\(features),"strength":\(strength),"iterations":\(iterations),"p50_ms":\(String(format: "%.3f", percentile(all, 0.5))),"p95_ms":\(String(format: "%.3f", percentile(all, 0.95))),"min_ms":\(String(format: "%.3f", all.first ?? -1)),"first50_median_ms":\(String(format: "%.3f", median(first))),"last50_median_ms":\(String(format: "%.3f", median(last))),"memory_start_mb":\(String(format: "%.1f", startMemory)),"memory_end_mb":\(String(format: "%.1f", endMemory)),"thermal_state":\(thermal)}
""")

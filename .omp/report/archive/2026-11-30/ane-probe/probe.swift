import Foundation
import CoreML
import CoreGraphics
import ImageIO

let inputDir = URL(fileURLWithPath: "/Users/ahogek/Movies/PS5Enhancement/sdr")
let modelURL = URL(fileURLWithPath: "/tmp/ane-probe/CuNNy4x16.mlmodelc")
let outDir = URL(fileURLWithPath: "/tmp/ane-probe/out")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let W = 1920, H = 1080, OW = W * 2, OH = H * 2

func loadNV12(_ url: URL) throws -> (Y: [UInt8], C: [UInt8]) {
    let data = [UInt8](try Data(contentsOf: url))
    let yCount = W * H
    guard data.count >= yCount + W * H / 2 else { throw NSError(domain: "probe", code: 1) }
    return (Array(data[0..<yCount]), Array(data[yCount..<yCount + W * H / 2]))
}

func rgbFromYUV(y: UInt8, cb: UInt8, cr: UInt8) -> (Float, Float, Float) {
    let yy = max(0, min(1, (Float(y) - 16) / 219))
    let u = (Float(cb) - 128) / 224
    let v = (Float(cr) - 128) / 224
    return (max(0, min(1, yy + 1.5748 * v)),
            max(0, min(1, yy - 0.1873 * u - 0.4681 * v)),
            max(0, min(1, yy + 1.8556 * u)))
}

let frameURL = inputDir.appendingPathComponent("frame-000.yuv")
let (Y, C) = try loadNV12(frameURL)
let input = try MLMultiArray(shape: [1, 3, NSNumber(value: H), NSNumber(value: W)], dataType: .float16)
let ip = input.dataPointer.bindMemory(to: Float16.self, capacity: 3 * H * W)
for row in 0..<H {
    for col in 0..<W {
        let ci = (row / 2) * W + (col / 2) * 2
        let (r, g, b) = rgbFromYUV(y: Y[row * W + col], cb: C[ci], cr: C[ci + 1])
        let i = row * W + col
        ip[i] = Float16(r)
        ip[H * W + i] = Float16(g)
        ip[2 * H * W + i] = Float16(b)
    }
}

let config = MLModelConfiguration()
let mode = CommandLine.arguments.dropFirst().first ?? "ane"
switch mode {
case "cpu": config.computeUnits = .cpuOnly
case "gpu": config.computeUnits = .cpuAndGPU
case "all": config.computeUnits = .all
default: config.computeUnits = .cpuAndNeuralEngine
}
let model = try MLModel(contentsOf: modelURL, configuration: config)
print("model loaded; computeUnits=\(config.computeUnits.rawValue)")

func run() throws -> MLMultiArray {
    let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": input]))
    guard let arr = out.featureValue(for: "output")?.multiArrayValue else {
        throw NSError(domain: "probe", code: 2)
    }
    return arr
}
for _ in 0..<2 { _ = try run() }
var times: [Double] = []
var output: MLMultiArray!
for _ in 0..<5 {
    let t = CFAbsoluteTimeGetCurrent()
    output = try run()
    times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
}
print("ANE prediction ms:", times.map { String(format: "%.2f", $0) }.joined(separator: ", "))
print("median", times.sorted()[2], "min", times.min()!, "max", times.max()!)

let op = output.dataPointer.bindMemory(to: Float16.self, capacity: 3 * OH * OW)
var rgba = [UInt8](repeating: 255, count: OW * OH * 4)
for y in 0..<OH {
    for x in 0..<OW {
        let i = y * OW + x
        rgba[i * 4] = UInt8(max(0, min(255, Float(op[i]) * 255)))
        rgba[i * 4 + 1] = UInt8(max(0, min(255, Float(op[OH * OW + i]) * 255)))
        rgba[i * 4 + 2] = UInt8(max(0, min(255, Float(op[2 * OH * OW + i]) * 255)))
    }
}
func writePNG(_ bytes: [UInt8], _ w: Int, _ h: Int, _ name: String) {
    let cs = CGColorSpaceCreateDeviceRGB()
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: w * 4, space: cs,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let url = outDir.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}
writePNG(rgba, OW, OH, "ane.png")
print("wrote", outDir.appendingPathComponent("ane.png").path)

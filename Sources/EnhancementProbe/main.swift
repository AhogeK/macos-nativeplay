import CoreGraphics
import Foundation
import ImageIO
import Metal
import MetalFX
import QuartzCore
import RenderShaders
import simd

// Offline Stage 0 probe: raw decoded PS5 planes -> Catmull-Rom or MTLFXSpatialScaler.
// The input is the exact native stream (8-bit 420v or 10-bit x420 PQ), not a screen recording.

private struct Meta: Decodable {
    let frames: Int
    let width: Int
    let height: Int
    let pixelFormat: UInt32
    let bitsPerComponent: Int
    let planes: Int
    let bytesPerRowY: Int
    let heightY: Int
    let bytesPerRowC: Int
    let heightC: Int
    let matrix: String
    let transfer: String
    let primaries: String
    let chromaLocation: String
    let filePattern: String
}

private struct Uniforms {
    var matrix: simd_float3x3
    var offset: simd_float3
    var chroma: simd_float4
    var scale: Float
}

private struct CombineUniforms {
    var matrix: simd_float3x3
    var offset: simd_float3
    var chroma: simd_float4
    var scale: Float
    var strength: Float
    var clampOn: Float
    var hdr: Float
}
private struct RcasUniforms {
    var sharpness: Float
    var hdr: Float
}
private struct ClearUniforms {
    var matrix: simd_float3x3
    var offset: simd_float3
    var chroma: simd_float4
    var scale: Float
    var hdr: Float
    var cleanup: Float
    var restorationMode: UInt32
    var restorationStrength: Float
}

private struct ClampedCasUniforms {
    var strength: Float
}
private struct ClearScaleUniforms {
    var hdr: Float
    var thin: Float
}
private struct FrameMetrics: Codable {
    let frame: Int
    let arm: String
    let gpuMs: Double
    let mean: Double
    let p99: Double
    let max: Double
    let gradient: Double
    let psnrVsCatmull: Double?
    let inputMaxNits: Double?
}

private enum RestoreMode: String, Equatable {
    case off
    case legacyClear
    case classic
    case classicClampedCas

    init?(cli: String) {
        switch cli {
        case "off": self = .off
        case "legacyClear", "legacy": self = .legacyClear
        case "classic": self = .classic
        case "classicClampedCas", "classic-cas": self = .classicClampedCas
        default: return nil
        }
    }

    var cleanup: Float { self == .legacyClear ? 1 : 0 }
    var shaderMode: UInt32 { self == .classic || self == .classicClampedCas ? 1 : 0 }
}

private struct RestoreMetrics: Codable {
    let frame: Int
    let mode: String
    let strength: Float
    let gpuMsMedian: Double
    let gpuMsMin: Double
    let gpuMsMax: Double
    let gpuMsRuns: [Double]
    let deltaMs: Double
    let gradient: Double
    let psnrVsOff: Double?
    let residualMaxULP: Int
    let residualMaxLSB: Double
    let residualChangedChannels: Int
    let clearMsMedian: Double?
    let casStrength: Float?
    let casMsMedian: Double?
    let casDeltaMs: Double?
}
private struct TemporalSample: Codable {
    let frame: Int
    let catmullDelta: Double
    let crispDelta: Double
    let ratio: Double
}

private enum ProbeError: Error, CustomStringConvertible {
    case missing(String)
    case unsupported(String)
    case metal(String)

    var description: String {
        switch self {
        case .missing(let s): return s
        case .unsupported(let s): return s
        case .metal(let s): return s
        }
    }
}

private final class Probe {
    let input: URL
    let output: URL
    let meta: Meta
    let scale: Float
    let limit: Int
    let stride: Int
    let pngEvery: Int
    let useHDRLinear: Bool
    let strength: Float
    let cnnPreset: String
    let temporal: Bool
    let rcasSharpness: Float
    let restore: RestoreMode?
    let restoreStrength: Float
    let casStrength: Float
    let repeatCount: Int
    let isHDR: Bool

    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary
    let yuvPipeline: MTLRenderPipelineState
    let catmullPipeline: MTLRenderPipelineState
    let pqLinearPipeline: MTLRenderPipelineState
    let linearPQPipeline: MTLRenderPipelineState
    let spatial: MTLFXSpatialScaler
    let combinePipeline: MTLRenderPipelineState
    let rcasPipeline: MTLRenderPipelineState
    let catmullClampPipeline: MTLRenderPipelineState
    let easuPipeline: MTLRenderPipelineState
    let clearPipeline: MTLRenderPipelineState
    let clampedCasPipeline: MTLRenderPipelineState
    let ewaPipeline: MTLRenderPipelineState
    let jincLut: MTLBuffer
    let forwardLut: MTLBuffer
    let transferLut: MTLBuffer
    let neural: NeuralUpscaler?
    let outWidth: Int
    let outHeight: Int
    let chromaWidth: Int
    let isTenBit: Bool
    let uniforms: Uniforms

    init(input: URL, output: URL, scale: Float, limit: Int, stride: Int, pngEvery: Int,
         useHDRLinear: Bool, strength: Float, cnnPreset: String, temporal: Bool,
         rcasSharpness: Float, restore: RestoreMode?, restoreStrength: Float,
         casStrength: Float, repeatCount: Int) throws {
        self.input = input
        self.output = output
        self.scale = scale
        self.limit = limit
        self.stride = stride
        self.pngEvery = pngEvery
        self.useHDRLinear = useHDRLinear
        self.strength = strength
        self.cnnPreset = cnnPreset
        self.temporal = temporal
        self.rcasSharpness = rcasSharpness
        self.restore = restore
        self.restoreStrength = restoreStrength
        self.casStrength = casStrength
        self.repeatCount = max(1, repeatCount)
        let metaURL = input.appendingPathComponent("meta.json")
        guard let metaData = try? Data(contentsOf: metaURL) else {
            throw ProbeError.missing("missing \(metaURL.path)")
        }
        self.meta = try JSONDecoder().decode(Meta.self, from: metaData)
        guard meta.planes >= 2, meta.width > 0, meta.height > 0 else {
            throw ProbeError.unsupported("unsupported plane layout")
        }
        self.isHDR = meta.transfer == "SMPTE_ST_2084_PQ"
        self.isTenBit = meta.bitsPerComponent >= 10
        let exact1440 = abs(scale - 1.333) < 0.01
        self.outWidth = exact1440 ? 2560 : max(2, Int((Float(meta.width) * scale).rounded()) & ~1)
        self.outHeight = exact1440 ? 1440 : max(2, Int((Float(meta.height) * scale).rounded()) & ~1)
        self.chromaWidth = max(1, meta.bytesPerRowC / (isTenBit ? 4 : 2))

        guard let device = MTLCreateSystemDefaultDevice() else {
            throw ProbeError.metal("no Metal device")
        }
        self.device = device
        guard let queue = device.makeCommandQueue() else {
            throw ProbeError.metal("no command queue")
        }
        self.queue = queue
        let lib = try device.makeLibrary(source: renderShaderSource + clearShaderSource + clampedCasShaderSource, options: nil)
        self.library = lib

        func pipeline(_ fragment: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "vmain")
            d.fragmentFunction = lib.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = .rgba16Float
            do { return try device.makeRenderPipelineState(descriptor: d) }
            catch { throw ProbeError.metal("pipeline \(fragment): \(error)") }
        }
        self.yuvPipeline = try pipeline("fmain")
        self.catmullPipeline = try pipeline("pfrag")
        self.pqLinearPipeline = try pipeline("pqlinear")
        self.linearPQPipeline = try pipeline("linearpq")
        self.combinePipeline = try pipeline("lumacnn")
        self.rcasPipeline = try pipeline("rcas")
        self.catmullClampPipeline = try pipeline("catmullclamp")
        self.easuPipeline = try pipeline("easu")
        self.clearPipeline = try pipeline("clearfrag")
        self.clampedCasPipeline = try pipeline("clampedCasFrag")
        self.ewaPipeline = try pipeline("ewaLanczos")
        self.jincLut = Self.makeJincLut(device)
        self.forwardLut = Self.makeSDRForwardLut(device)
        self.transferLut = Self.makeTransferLut(device)

        let sd = MTLFXSpatialScalerDescriptor()
        sd.inputWidth = meta.width
        sd.inputHeight = meta.height
        sd.outputWidth = outWidth
        sd.outputHeight = outHeight
        sd.colorTextureFormat = .rgba16Float
        sd.outputTextureFormat = .rgba16Float
        sd.colorProcessingMode = (isHDR && useHDRLinear) ? .hdr : .perceptual
        guard let spatial = sd.makeSpatialScaler(device: device) else {
            throw ProbeError.metal("MTLFXSpatialScaler unsupported for \(meta.width)x\(meta.height) -> \(outWidth)x\(outHeight)")
        }
        self.spatial = spatial
        self.uniforms = Probe.makeUniforms(meta: meta, isTenBit: isTenBit)
        let network = cnnPreset == "fast" ? fsrcnnxFast : fsrcnnxHQ
        if let neural = NeuralUpscaler(device: device, network: network) {
            print("probe: cnn preset \(cnnPreset) matrixUnits \(neural.usesMatrixUnits)")
            self.neural = neural
        } else {
            print("probe: \(cnnPreset) luma network unavailable")
            self.neural = nil
        }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    private static func makeJincLut(_ device: MTLDevice) -> MTLBuffer {
        let count = 128
        let radius = 2.1912
        let blur = 0.92
        var values = [Float16](repeating: 0, count: count)
        for i in 0..<count {
            let u = Double(i) / Double(count - 1)
            let r = sqrt(u) * radius
            func jinc(_ v: Double) -> Double {
                if abs(v) < 1e-9 { return 1.0 }
                return 2.0 * Darwin.j1(v) / v
            }
            values[i] = Float16(jinc(Double.pi * r / blur) * jinc(Double.pi * r / (blur * radius)))
        }
        return device.makeBuffer(bytes: values, length: count * MemoryLayout<Float16>.stride,
                                 options: .storageModeShared)!
    }

    private static func makeSDRForwardLut(_ device: MTLDevice) -> MTLBuffer {
        let count = 4096
        let center = 0.75, slope = 6.5
        let offset = 1.0 / (1.0 + exp(slope * center))
        let scale = 1.0 / (1.0 + exp(slope * (center - 1.0))) - offset
        let bias = log(offset / (1.0 - offset))
        var values = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let encoded = Double(i) / Double(count - 1)
            let linear = pow(encoded, 2.4)
            let sig = min(max(linear * scale + offset, 0.000001), 0.999999)
            let value = (log(sig / (1.0 - sig)) - bias) / slope
            values[i] = Float(min(max(value, 0), 1))
        }
        return device.makeBuffer(bytes: values, length: count * MemoryLayout<Float>.stride,
                                 options: .storageModeShared)!
    }

    private static func makeTransferLut(_ device: MTLDevice) -> MTLBuffer {
        let count = 4096
        let center = 0.75, slope = 6.5
        let offset = 1.0 / (1.0 + exp(slope * center))
        let scale = 1.0 / (1.0 + exp(slope * (center - 1.0))) - offset
        var values = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let x = Double(i) / Double(count - 1)
            let v = min(max(x, 0), 1)
            let bias = log(offset / (1.0 - offset))
            let raw = 1.0 / (1.0 + exp(-(v * slope + bias)))
            let linear = min(max((raw - offset) / scale, 0), 1)
            values[i] = Float(min(max(pow(linear, 1.0 / 2.4), 0), 1))
        }
        return device.makeBuffer(bytes: values, length: count * MemoryLayout<Float>.stride,
                                 options: .storageModeShared)!
    }

    private static func makeUniforms(meta: Meta, isTenBit: Bool) -> Uniforms {
        let full = meta.pixelFormat == 875704422 || meta.pixelFormat == 2016686642
        let is2020 = meta.matrix == "ITU_R_2020"
        let is601 = meta.matrix == "ITU_R_601_4"
        let (kr, kb): (Float, Float) = is2020 ? (0.2627, 0.0593) : is601 ? (0.299, 0.114) : (0.2126, 0.0722)
        let kg = 1 - kr - kb
        let maxV: Float = isTenBit ? 1023 : 255
        let yOff: Float = full ? 0 : (isTenBit ? 64.0 : 16.0) / maxV
        let cOff: Float = (isTenBit ? 512.0 : 128.0) / maxV
        let sy: Float = full ? 1 : maxV / (isTenBit ? 876.0 : 219.0)
        let sc: Float = full ? 1 : maxV / (isTenBit ? 896.0 : 224.0)
        let sampleScale: Float = isTenBit ? 65535.0 / 65472.0 : 1
        let m = simd_float3x3(columns: (
            simd_float3(sy, sy, sy),
            simd_float3(0, -2 * (1 - kb) * kb / kg, 2 * (1 - kb)) * sc,
            simd_float3(2 * (1 - kr), -2 * (1 - kr) * kr / kg, 0) * sc))
        let shift: Float = meta.chromaLocation == "Left" ? 0.25 : 0
        return Uniforms(matrix: m, offset: simd_float3(yOff, cOff, cOff),
                        chroma: simd_float4(shift, 0, 0, 0), scale: sampleScale)
    }

    func run() throws {
        let available = meta.frames
        let selected = (0..<min(limit, available)).map { $0 * stride }.filter { $0 < available }
        guard !selected.isEmpty else { throw ProbeError.unsupported("no frames selected") }
        if let restore {
            try runRestore(selected: selected, mode: restore)
            return
        }
        if temporal {
            try runTemporal(selected: selected)
            return
        }
        print("probe: \(input.lastPathComponent) \(meta.width)x\(meta.height) \(isHDR ? "HDR10 PQ" : "SDR") -> \(outWidth)x\(outHeight), \(selected.count) frames")
        var all: [FrameMetrics] = []
        for (n, index) in selected.enumerated() {
            let frame = try loadFrame(index)
            let (y, c) = try makeSourceTextures(frame)
            if ProcessInfo.processInfo.environment["PS5STREAM_EWA_ONLY"] == "1", !isHDR {
                let linear = try encodeClearLinear(y: y, c: c)
                let no = try makeOutputTexture()
                let thin = try makeOutputTexture()
                let noMs = try encodeEWA(input: linear, output: no, thin: false)
                let thinMs = try encodeEWA(input: linear, output: thin, thin: true)
                let noPixels = readPixels(no)
                let thinPixels = readPixels(thin)
                let noMetrics = measure(frame: index, arm: "ewa", gpuMs: noMs,
                                        pixels: noPixels, inputMaxNits: nil)
                let thinMetrics = measure(frame: index, arm: "ewa-thin", gpuMs: thinMs,
                                          pixels: thinPixels, inputMaxNits: nil)
                try writePNG(noPixels, name: String(format: "frame-%03d-ewa.png", index))
                try writePNG(thinPixels, name: String(format: "frame-%03d-ewa-thin.png", index))
                print(String(format: "frame %3d  ewa %6.2f ms grad %.4f max %.3f | thin %6.2f ms grad %.4f max %.3f",
                             index, noMs, noMetrics.gradient, noMetrics.max,
                             thinMs, thinMetrics.gradient, thinMetrics.max))
                return
            }
            let rgb = try makeRGB(y: y, c: c)
            let catmull = try makeOutputTexture()
            let spatialPrivate = try makeOutputTexture(privateStorage: true)
            let spatialReadback = try makeOutputTexture(privateStorage: false)
            let catmullMs = try encodeCatmull(input: rgb, output: catmull)
            let spatialInput = (isHDR && useHDRLinear) ? try makeConverted(rgb, pipeline: pqLinearPipeline) : rgb
            let spatialMs = try encodeSpatial(input: spatialInput, output: spatialPrivate,
                                              readback: spatialReadback, hdr: isHDR && useHDRLinear)
            let sourcePixels = readPixels(rgb, width: meta.width, height: meta.height)
            let sourceMax = sourceMaxNits(sourcePixels, width: meta.width, height: meta.height)
            let catmullPixels = readPixels(catmull)
            let spatialPixels = readPixels(spatialReadback)
            let catmullMetrics = measure(frame: index, arm: "catmull", gpuMs: catmullMs,
                                         pixels: catmullPixels, inputMaxNits: sourceMax)
            let spatialMetrics = measure(frame: index, arm: "spatial", gpuMs: spatialMs,
                                         pixels: spatialPixels, reference: catmullPixels,
                                         inputMaxNits: sourceMax)
            all.append(catmullMetrics)
            all.append(spatialMetrics)
            print(String(format: "frame %3d  catmull %6.2f ms  spatial %6.2f ms  psnr %5.2f  grad %.3f/%.3f",
                         index, catmullMs, spatialMs, spatialMetrics.psnrVsCatmull ?? 0,
                         catmullMetrics.gradient, spatialMetrics.gradient))
            let catClamped = try makeOutputTexture()
            let catClampMs = try encodeCatmullClamp(input: rgb, output: catClamped)
            let catClampedPixels = readPixels(catClamped)
            let catClampMetrics = measure(frame: index, arm: "catmullclamp", gpuMs: catClampMs,
                                          pixels: catClampedPixels, inputMaxNits: sourceMax)
            all.append(catClampMetrics)
            print(String(format: "frame %3d  catClamp %6.2f ms  grad %.3f  max %.1f",
                         index, catClampMs, catClampMetrics.gradient, catClampMetrics.max))
            var ewaNoPixels: [Float] = []
            var ewaThinPixels: [Float] = []
            if !isHDR {
                let linearForEwa = try encodeClearLinear(y: y, c: c)
                let ewaNo = try makeOutputTexture()
                let ewaThin = try makeOutputTexture()
                let ewaNoMs = try encodeEWA(input: linearForEwa, output: ewaNo, thin: false)
                let ewaThinMs = try encodeEWA(input: linearForEwa, output: ewaThin, thin: true)
                ewaNoPixels = readPixels(ewaNo)
                ewaThinPixels = readPixels(ewaThin)
                let noMetrics = measure(frame: index, arm: "ewa", gpuMs: ewaNoMs,
                                        pixels: ewaNoPixels, reference: catmullPixels,
                                        inputMaxNits: sourceMax)
                let thinMetrics = measure(frame: index, arm: "ewa-thin", gpuMs: ewaThinMs,
                                          pixels: ewaThinPixels, reference: catmullPixels,
                                          inputMaxNits: sourceMax)
                all.append(noMetrics)
                all.append(thinMetrics)
                print(String(format: "frame %3d  ewa %6.2f ms  ewa-thin %6.2f ms  grad %.3f/%.3f",
                             index, ewaNoMs, ewaThinMs, noMetrics.gradient, thinMetrics.gradient))
                if ProcessInfo.processInfo.environment["PS5STREAM_EWA_ONLY"] == "1" {
                    try writePNG(ewaNoPixels, name: String(format: "frame-%03d-ewa.png", index))
                    try writePNG(ewaThinPixels, name: String(format: "frame-%03d-ewa-thin.png", index))
                    print("probe: EWA-only compare written")
                    return
                }
            }
            let easuOut = try makeOutputTexture()
            let easuMs = try encodeEASU(y: y, c: c, output: easuOut)
            let easuPixels = readPixels(easuOut)
            let easuMetrics = measure(frame: index, arm: "easU", gpuMs: easuMs,
                                      pixels: easuPixels, reference: catmullPixels,
                                      inputMaxNits: sourceMax)
            all.append(easuMetrics)
            print(String(format: "frame %3d  easU %6.2f ms  grad %.3f  max %.1f",
                         index, easuMs, easuMetrics.gradient, easuMetrics.max))
            let easuRcasOut = try makeOutputTexture()
            let easuRcasMs = try encodeRCAS(input: easuOut, output: easuRcasOut, hdr: isHDR)
            let easuRcasPixels = readPixels(easuRcasOut)
            let easuTotalMs = easuMs + easuRcasMs
            let easuRcasMetrics = measure(frame: index, arm: "easu+rcas", gpuMs: easuTotalMs,
                                           pixels: easuRcasPixels, reference: catmullPixels,
                                           inputMaxNits: sourceMax)
            all.append(easuRcasMetrics)
            print(String(format: "frame %3d  easU+rcas total %6.2f ms  grad %.3f  max %.1f",
                         index, easuTotalMs, easuRcasMetrics.gradient, easuRcasMetrics.max))
            let rcasOut = try makeOutputTexture()
            let rcasMs = try encodeRCAS(input: catClamped, output: rcasOut, hdr: isHDR)
            let rcasPixels = readPixels(rcasOut)
            let rcasMetrics = measure(frame: index, arm: "rcas", gpuMs: rcasMs,
                                      pixels: rcasPixels, reference: catmullPixels,
                                      inputMaxNits: sourceMax)
            all.append(rcasMetrics)
            print(String(format: "frame %3d  rcas %6.2f ms  grad %.3f  max %.1f",
                         index, rcasMs, rcasMetrics.gradient, rcasMetrics.max))
            if pngEvery > 0 && n % pngEvery == 0 {
                try writePNG(catmullPixels, name: String(format: "frame-%03d-catmull.png", index))
                try writePNG(catClampedPixels, name: String(format: "frame-%03d-catmullclamp.png", index))
                try writePNG(spatialPixels, name: String(format: "frame-%03d-spatial.png", index))
                try writePNG(rcasPixels, name: String(format: "frame-%03d-rcas.png", index))
                try writePNG(easuPixels, name: String(format: "frame-%03d-easu.png", index))
                try writePNG(easuRcasPixels, name: String(format: "frame-%03d-easu-rcas.png", index))
                if !ewaNoPixels.isEmpty {
                    try writePNG(ewaNoPixels, name: String(format: "frame-%03d-ewa.png", index))
                    try writePNG(ewaThinPixels, name: String(format: "frame-%03d-ewa-thin.png", index))
                }
            }
            if let neural, outWidth == meta.width * 2, outHeight == meta.height * 2 {
                let cnn = try encodeCNN(y: y, c: c, neural: neural)
                let cnnPixels = readPixels(cnn.texture)
                let cnnMetrics = measure(frame: index, arm: "cnn", gpuMs: cnn.ms,
                                         pixels: cnnPixels, reference: catmullPixels,
                                         inputMaxNits: sourceMax)
                all.append(cnnMetrics)
                print(String(format: "frame %3d  cnn %6.2f ms  grad %.3f  psnr %5.2f  max %.1f",
                             index, cnn.ms, cnnMetrics.gradient,
                             cnnMetrics.psnrVsCatmull ?? 0, cnnMetrics.max))
                if pngEvery > 0 && n % pngEvery == 0 {
                    try writePNG(cnnPixels, name: String(format: "frame-%03d-cnn.png", index))
                }
            }
            if n == 0 {
                print(String(format: "frame %3d  sourceMax %.1f | catmull max %.1f | rcas max %.1f",
                             index, sourceMax ?? 0, catmullMetrics.max, rcasMetrics.max))
            }
        }
        let data = try JSONEncoder().encode(all)
        try data.write(to: output.appendingPathComponent("metrics.json"), options: .atomic)
        print("probe: wrote \(output.path)/metrics.json")
    }

    private struct ClearRun {
        let ms: Double
        let runs: [Double]
        let pixels: [Float]
        let bits: [UInt16]
        let texture: MTLTexture
    }

    private func runRestore(selected: [Int], mode: RestoreMode) throws {
        guard !isHDR else {
            throw ProbeError.unsupported("--restore is SDR-only; HDR keeps the existing path")
        }
        guard abs(scale - 1) < 0.001 else {
            throw ProbeError.unsupported("--restore requires --scale 1, got \(scale)")
        }
        let usesClassic = mode == .classic || mode == .classicClampedCas
        let strength = usesClassic ? restoreStrength : 0
        print("probe: restore \(mode.rawValue) strength \(strength) cas \(casStrength) repeat \(repeatCount) on \(selected.count) frames")
        var all: [RestoreMetrics] = []
        for index in selected {
            let frame = try loadFrame(index)
            let (y, c) = try makeSourceTextures(frame)
            let off = try runClearMode(y: y, c: c, mode: .off, strength: 0)
            let clearMode: RestoreMode = mode == .classicClampedCas ? .classic : mode
            let clearRun = mode == .off
                ? off
                : try runClearMode(y: y, c: c, mode: clearMode, strength: strength)
            var selectedRun = clearRun
            var casRun: CasRun?
            if mode == .classicClampedCas {
                let run = try runClampedCas(input: clearRun.texture, strength: casStrength)
                casRun = run
                selectedRun = ClearRun(
                    ms: clearRun.ms + run.ms,
                    runs: clearRun.runs.map { $0 + run.ms },
                    pixels: readPixels(run.texture),
                    bits: readHalfBits(run.texture),
                    texture: run.texture)
            }
            let offMetrics = measure(frame: index, arm: "restore-off", gpuMs: off.ms,
                                     pixels: off.pixels)
            let selectedMetrics = measure(frame: index, arm: "restore-\(mode.rawValue)",
                                          gpuMs: selectedRun.ms, pixels: selectedRun.pixels,
                                          reference: mode == .off ? nil : off.pixels)
            let residual = mode == .off
                ? (maxULP: 0, maxLSB: 0.0, changed: 0)
                : compareHalf(off.bits, selectedRun.bits)
            let tag: String
            if mode == .classicClampedCas {
                tag = String(format: "classic-clamped-cas-c%.2f", casStrength)
            } else if mode == .classic {
                tag = String(format: "classic-s%.2f", strength)
            } else {
                tag = mode.rawValue
            }
            let metrics = RestoreMetrics(
                frame: index, mode: mode.rawValue, strength: strength,
                gpuMsMedian: selectedRun.ms,
                gpuMsMin: selectedRun.runs.min() ?? selectedRun.ms,
                gpuMsMax: selectedRun.runs.max() ?? selectedRun.ms,
                gpuMsRuns: selectedRun.runs,
                deltaMs: selectedRun.ms - off.ms,
                gradient: selectedMetrics.gradient,
                psnrVsOff: mode == .off ? nil : selectedMetrics.psnrVsCatmull,
                residualMaxULP: residual.maxULP,
                residualMaxLSB: residual.maxLSB,
                residualChangedChannels: residual.changed,
                clearMsMedian: mode == .classicClampedCas ? clearRun.ms : nil,
                casStrength: mode == .classicClampedCas ? casStrength : nil,
                casMsMedian: casRun?.ms,
                casDeltaMs: casRun?.ms)
            all.append(metrics)
            try writePNG(off.pixels, name: String(format: "frame-%03d-off.png", index))
            if mode != .off {
                try writePNG(selectedRun.pixels, name: String(format: "frame-%03d-\(tag).png", index))
            }
            print(String(format:
                "frame %3d  off %6.3f ms  %@ %6.3f ms  delta %+6.3f ms  cas %6.3f ms  grad %.4f/%.4f  psnr %5.2f  residual %d ULP / %.3f LSB",
                index, off.ms, tag, selectedRun.ms, selectedRun.ms - off.ms,
                casRun?.ms ?? 0, offMetrics.gradient, selectedMetrics.gradient,
                selectedMetrics.psnrVsCatmull ?? 99, residual.maxULP, residual.maxLSB))
        }
        let data = try JSONEncoder().encode(all)
        try data.write(to: output.appendingPathComponent("restore-metrics.json"), options: .atomic)
        print("probe: wrote \(output.path)/restore-metrics.json")
    }

    private func runClearMode(y: MTLTexture, c: MTLTexture, mode: RestoreMode,
                              strength: Float) throws -> ClearRun {
        let out = try makeOutputTexture()
        _ = try encodeClear(y: y, c: c, output: out, cleanup: mode.cleanup,
                            restorationMode: mode.shaderMode, strength: strength)
        var runs: [Double] = []
        runs.reserveCapacity(repeatCount)
        for _ in 0..<repeatCount {
            runs.append(try encodeClear(y: y, c: c, output: out, cleanup: mode.cleanup,
                                        restorationMode: mode.shaderMode, strength: strength))
        }
        let sorted = runs.sorted()
        return ClearRun(ms: sorted[sorted.count / 2], runs: runs,
                        pixels: readPixels(out), bits: readHalfBits(out), texture: out)
    }

    private struct CasRun {
        let ms: Double
        let runs: [Double]
        let texture: MTLTexture
    }

    private func runClampedCas(input: MTLTexture, strength: Float) throws -> CasRun {
        let out = try makeOutputTexture()
        _ = try encodeClampedCas(input: input, output: out, strength: strength)
        var runs: [Double] = []
        runs.reserveCapacity(repeatCount)
        for _ in 0..<repeatCount {
            runs.append(try encodeClampedCas(input: input, output: out, strength: strength))
        }
        let sorted = runs.sorted()
        return CasRun(ms: sorted[sorted.count / 2], runs: runs, texture: out)
    }

    private func readHalfBits(_ texture: MTLTexture) -> [UInt16] {
        var raw = [UInt16](repeating: 0, count: outWidth * outHeight * 4)
        raw.withUnsafeMutableBytes { bytes in
            texture.getBytes(bytes.baseAddress!, bytesPerRow: outWidth * 8,
                             from: MTLRegionMake2D(0, 0, outWidth, outHeight), mipmapLevel: 0)
        }
        return raw
    }

    private func compareHalf(_ a: [UInt16], _ b: [UInt16]) -> (maxULP: Int, maxLSB: Double, changed: Int) {
        var maxULP = 0
        var maxLSB = 0.0
        var changed = 0
        let count = min(a.count, b.count)
        var i = 0
        while i + 3 < count {
            for channel in 0..<3 {
                let x = a[i + channel]
                let y = b[i + channel]
                if x != y {
                    changed += 1
                    maxULP = max(maxULP, abs(Int(x) - Int(y)))
                    let fx = Float(Float16(bitPattern: x))
                    let fy = Float(Float16(bitPattern: y))
                    maxLSB = max(maxLSB, Double(abs(fx - fy)) * 255.0)
                }
            }
            i += 4
        }
        return (maxULP, maxLSB, changed)
    }

    /// The legal HDR reference: peak nits in the un-scaled 1080p RGB conversion.
    private func sourceMaxNits(_ pixels: [Float], width: Int, height: Int) -> Double? {
        guard isHDR else { return nil }
        var maxValue: Double = 0
        for i in 0..<(width * height) {
            let v = Double(pixels[i * 3]) * 0.2126 + Double(pixels[i * 3 + 1]) * 0.7152 + Double(pixels[i * 3 + 2]) * 0.0722
            maxValue = max(maxValue, Double(pqToNits(Float(v))))
        }
        return maxValue
    }
    private func runTemporal(selected: [Int]) throws {
        var previousCatmull: [Float]?
        var previousCrisp: [Float]?
        var samples: [TemporalSample] = []
        for index in selected {
            let frame = try loadFrame(index)
            let (y, c) = try makeSourceTextures(frame)
            let rgb = try makeRGB(y: y, c: c)
            let catmull = try makeOutputTexture()
            _ = try encodeCatmull(input: rgb, output: catmull)
            let easu = try makeOutputTexture()
            _ = try encodeEASU(y: y, c: c, output: easu)
            let crisp = try makeOutputTexture()
            _ = try encodeRCAS(input: easu, output: crisp, hdr: isHDR)
            let catMap = laplacian(readPixels(catmull))
            let crispMap = laplacian(readPixels(crisp))
            if let pc = previousCatmull, let pr = previousCrisp {
                let cd = meanDelta(catMap, pc)
                let rd = meanDelta(crispMap, pr)
                let ratio = cd > 0 ? rd / cd : 0
                samples.append(TemporalSample(frame: index, catmullDelta: cd, crispDelta: rd, ratio: ratio))
                print(String(format: "motion %3d  cat %.5f  crisp %.5f  ratio %.2f", index, cd, rd, ratio))
            }
            previousCatmull = catMap
            previousCrisp = crispMap
        }
        let data = try JSONEncoder().encode(samples)
        try data.write(to: output.appendingPathComponent("temporal.json"), options: .atomic)
        let mean = samples.map(\.ratio).reduce(0, +) / Double(max(1, samples.count))
        print(String(format: "probe: temporal ratio mean %.2f over %d frames", mean, samples.count))
    }

    private func laplacian(_ pixels: [Float]) -> [Float] {
        let step = 4
        let w = max(1, outWidth / step)
        let h = max(1, outHeight / step)
        var out = [Float](repeating: 0, count: w * h)
        func luma(_ x: Int, _ y: Int) -> Float {
            let i = (min(outHeight - 1, max(0, y)) * outWidth + min(outWidth - 1, max(0, x))) * 3
            return pixels[i] * 0.2126 + pixels[i + 1] * 0.7152 + pixels[i + 2] * 0.0722
        }
        for by in 0..<h {
            for bx in 0..<w {
                let x = bx * step, y = by * step
                let value = abs(4 * luma(x, y) - luma(x - step, y) - luma(x + step, y)
                                - luma(x, y - step) - luma(x, y + step))
                out[by * w + bx] = value
            }
        }
        return out
    }

    private func meanDelta(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var sum: Double = 0
        for i in a.indices { sum += abs(Double(a[i] - b[i])) }
        return sum / Double(a.count)
    }
    private func loadFrame(_ index: Int) throws -> Data {
        let url = input.appendingPathComponent(String(format: meta.filePattern, index))
        guard let data = try? Data(contentsOf: url) else {
            throw ProbeError.missing("missing \(url.path)")
        }
        let need = meta.bytesPerRowY * meta.heightY + meta.bytesPerRowC * meta.heightC
        guard data.count >= need else {
            throw ProbeError.unsupported("short \(url.lastPathComponent): \(data.count) < \(need)")
        }
        return data
    }

    private func makeTexture(_ format: MTLPixelFormat, width: Int, height: Int,
                             usage: MTLTextureUsage) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
                                                         width: width, height: height, mipmapped: false)
        d.usage = usage
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else {
            throw ProbeError.metal("texture alloc \(width)x\(height) \(format)")
        }
        return t
    }

    private func makeSourceTextures(_ data: Data) throws -> (MTLTexture, MTLTexture) {
        let yFormat: MTLPixelFormat = isTenBit ? .r16Unorm : .r8Unorm
        let cFormat: MTLPixelFormat = isTenBit ? .rg16Unorm : .rg8Unorm
        let y = try makeTexture(yFormat, width: meta.width, height: meta.heightY, usage: .shaderRead)
        let c = try makeTexture(cFormat, width: chromaWidth, height: meta.heightC, usage: .shaderRead)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            y.replace(region: MTLRegionMake2D(0, 0, meta.width, meta.heightY),
                      mipmapLevel: 0, withBytes: base, bytesPerRow: meta.bytesPerRowY)
            c.replace(region: MTLRegionMake2D(0, 0, chromaWidth, meta.heightC),
                      mipmapLevel: 0, withBytes: base.advanced(by: meta.bytesPerRowY * meta.heightY),
                      bytesPerRow: meta.bytesPerRowC)
        }
        return (y, c)
    }

    private func makeRGB(y: MTLTexture, c: MTLTexture) throws -> MTLTexture {
        let out = try makeTexture(.rgba16Float, width: meta.width, height: meta.height,
                                  usage: [.shaderRead, .renderTarget])
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = out
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(yuvPipeline)
        enc.setFragmentTexture(y, index: 0)
        enc.setFragmentTexture(c, index: 1)
        var u = uniforms
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return out
    }

    private func encodeRCAS(input: MTLTexture, output: MTLTexture, hdr: Bool) throws -> Double {
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = output
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(rcasPipeline)
        enc.setFragmentTexture(input, index: 0)
        var u = RcasUniforms(sharpness: rcasSharpness, hdr: hdr ? 1 : 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<RcasUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return elapsed(cb)
    }
    private func encodeCNN(y: MTLTexture, c: MTLTexture, neural: NeuralUpscaler) throws -> (ms: Double, texture: MTLTexture) {
        let cb = queue.makeCommandBuffer()!
        guard let cnnY = neural.encode(cb, luma: y) else {
            throw ProbeError.metal("FSRCNNX encode failed")
        }
        let out = try makeOutputTexture()
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = out
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(combinePipeline)
        enc.setFragmentTexture(cnnY, index: 0)
        enc.setFragmentTexture(y, index: 1)
        enc.setFragmentTexture(c, index: 2)
        var u = CombineUniforms(matrix: uniforms.matrix, offset: uniforms.offset,
                                chroma: uniforms.chroma, scale: uniforms.scale,
                                strength: strength, clampOn: 1, hdr: isHDR ? 1 : 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<CombineUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return (elapsed(cb), out)
    }
    private func makeConverted(_ input: MTLTexture, pipeline: MTLRenderPipelineState) throws -> MTLTexture {
        let out = try makeTexture(.rgba16Float, width: input.width, height: input.height,
                                  usage: [.shaderRead, .renderTarget])
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = out
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(input, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return out
    }
    private func makeOutputTexture(privateStorage: Bool = false) throws -> MTLTexture {
        let usage: MTLTextureUsage = privateStorage ? [.shaderRead, .shaderWrite] : [.shaderRead, .shaderWrite, .renderTarget]
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                         width: outWidth, height: outHeight, mipmapped: false)
        d.usage = usage
        d.storageMode = privateStorage ? .private : .shared
        guard let t = device.makeTexture(descriptor: d) else {
            throw ProbeError.metal("output texture alloc \(outWidth)x\(outHeight)")
        }
        return t
    }

    private func encodeCatmullClamp(input: MTLTexture, output: MTLTexture) throws -> Double {
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = output
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(catmullClampPipeline)
        enc.setFragmentTexture(input, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return elapsed(cb)
    }

    private func encodeEASU(y: MTLTexture, c: MTLTexture, output: MTLTexture) throws -> Double {
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = output
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(easuPipeline)
        enc.setFragmentTexture(y, index: 0)
        enc.setFragmentTexture(c, index: 1)
        var u = uniforms
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return elapsed(cb)
    }
    private func encodeClearLinear(y: MTLTexture, c: MTLTexture) throws -> MTLTexture {
        let out = try makeOutputTexture()
        _ = try encodeClear(y: y, c: c, output: out, cleanup: 0,
                            restorationMode: 0, strength: 0)
        return out
    }

    private func encodeClear(y: MTLTexture, c: MTLTexture, output: MTLTexture,
                             cleanup: Float, restorationMode: UInt32,
                             strength: Float) throws -> Double {
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = output
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(clearPipeline)
        enc.setFragmentTexture(y, index: 0)
        enc.setFragmentTexture(c, index: 1)
        var u = ClearUniforms(matrix: uniforms.matrix, offset: uniforms.offset,
                              chroma: uniforms.chroma, scale: uniforms.scale,
                              hdr: 0, cleanup: cleanup,
                              restorationMode: restorationMode,
                              restorationStrength: strength)
        enc.setFragmentBytes(&u, length: MemoryLayout<ClearUniforms>.stride, index: 0)
        enc.setFragmentBuffer(forwardLut, offset: 0, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return elapsed(cb)
    }

    private func encodeClampedCas(input: MTLTexture, output: MTLTexture,
                                  strength: Float) throws -> Double {
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = output
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(clampedCasPipeline)
        enc.setFragmentTexture(input, index: 0)
        var u = ClampedCasUniforms(strength: strength)
        enc.setFragmentBytes(&u, length: MemoryLayout<ClampedCasUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return elapsed(cb)
    }

    private func encodeEWA(input: MTLTexture, output: MTLTexture, thin: Bool) throws -> Double {
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = output
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setViewport(MTLViewport(originX: 0, originY: 0,
                                    width: Double(outWidth), height: Double(outHeight),
                                    znear: 0, zfar: 1))
        enc.setRenderPipelineState(ewaPipeline)
        enc.setFragmentTexture(input, index: 0)
        enc.setFragmentBuffer(jincLut, offset: 0, index: 1)
        enc.setFragmentBuffer(transferLut, offset: 0, index: 2)
        var u = ClearScaleUniforms(hdr: 0, thin: thin ? 1 : 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<ClearScaleUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return elapsed(cb)
    }

    private func encodeCatmull(input: MTLTexture, output: MTLTexture) throws -> Double {
        let cb = queue.makeCommandBuffer()!
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = output
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
        enc.setRenderPipelineState(catmullPipeline)
        enc.setFragmentTexture(input, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return elapsed(cb)
    }

    private func encodeSpatial(input: MTLTexture, output: MTLTexture, readback: MTLTexture,
                               hdr: Bool) throws -> Double {
        let cb = queue.makeCommandBuffer()!
        spatial.colorTexture = input
        spatial.outputTexture = output
        spatial.encode(commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()
        let scalerMs = elapsed(cb)

        // The scaler requires a private output. SDR can blit it verbatim; HDR output is linear,
        // so convert back to PQ before comparison with the PQ Catmull baseline.
        if hdr {
            let c = queue.makeCommandBuffer()!
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = readback
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].storeAction = .store
            let enc = c.makeRenderCommandEncoder(descriptor: rp)!
            enc.setRenderPipelineState(linearPQPipeline)
            enc.setFragmentTexture(output, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            c.commit()
            c.waitUntilCompleted()
        } else {
            let c = queue.makeCommandBuffer()!
            let blit = c.makeBlitCommandEncoder()!
            blit.copy(from: output, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: outWidth, height: outHeight, depth: 1),
                      to: readback, destinationSlice: 0, destinationLevel: 0,
                      destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.endEncoding()
            c.commit()
            c.waitUntilCompleted()
        }
        return scalerMs
    }

    private func elapsed(_ cb: MTLCommandBuffer) -> Double {
        let gpu = (cb.gpuEndTime - cb.gpuStartTime) * 1000
        return gpu > 0 ? gpu : 0
    }

    private func readPixels(_ texture: MTLTexture) -> [Float] {
        readPixels(texture, width: outWidth, height: outHeight)
    }

    private func readPixels(_ texture: MTLTexture, width: Int, height: Int) -> [Float] {
        var raw = [UInt16](repeating: 0, count: width * height * 4)
        raw.withUnsafeMutableBytes { bytes in
            texture.getBytes(bytes.baseAddress!, bytesPerRow: width * 8,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        var out = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            out[i * 3] = Float(Float16(bitPattern: raw[i * 4]))
            out[i * 3 + 1] = Float(Float16(bitPattern: raw[i * 4 + 1]))
            out[i * 3 + 2] = Float(Float16(bitPattern: raw[i * 4 + 2]))
        }
        return out
    }

    private func measure(frame: Int, arm: String, gpuMs: Double, pixels: [Float],
                         reference: [Float]? = nil, inputMaxNits: Double? = nil) -> FrameMetrics {
        var sum: Double = 0
        var maxValue: Double = 0
        var samples: [Double] = []
        samples.reserveCapacity(pixels.count / 12)
        var gradient: Double = 0
        var gradientCount = 0
        let step = 2
        var y = 0
        while y < outHeight {
            var x = 0
            while x < outWidth {
                let i = (y * outWidth + x) * 3
                let luma = Double(pixels[i]) * 0.2126 + Double(pixels[i + 1]) * 0.7152 + Double(pixels[i + 2]) * 0.0722
                let value = isHDR ? Double(pqToNits(Float(luma))) : luma
                sum += value
                maxValue = max(maxValue, value)
                samples.append(value)
                if x + step < outWidth {
                    let j = (y * outWidth + x + step) * 3
                    let right = Double(pixels[j]) * 0.2126 + Double(pixels[j + 1]) * 0.7152 + Double(pixels[j + 2]) * 0.0722
                    gradient += abs(right - luma)
                    gradientCount += 1
                }
                x += step
            }
            y += step
        }
        samples.sort()
        let p99 = samples.isEmpty ? 0 : samples[min(samples.count - 1, Int(Double(samples.count) * 0.99))]
        var psnr: Double?
        if let reference, reference.count == pixels.count {
            var mse: Double = 0
            var n = 0
            var i = 0
            while i < pixels.count {
                let d0 = Double(pixels[i] - reference[i])
                let d1 = Double(pixels[i + 1] - reference[i + 1])
                let d2 = Double(pixels[i + 2] - reference[i + 2])
                mse += d0 * d0 + d1 * d1 + d2 * d2
                n += 3
                i += 3 * 2
            }
            mse /= Double(max(1, n))
            psnr = mse > 0 ? 10 * log10(1.0 / mse) : 99
        }
        return FrameMetrics(frame: frame, arm: arm, gpuMs: gpuMs,
                            mean: sum / Double(max(1, samples.count)), p99: p99,
                            max: maxValue, gradient: gradient / Double(max(1, gradientCount)),
                            psnrVsCatmull: psnr, inputMaxNits: inputMaxNits)
    }

    private func writePNG(_ pixels: [Float], name: String) throws {
        var rgba = [UInt8](repeating: 0, count: outWidth * outHeight * 4)
        for i in 0..<(outWidth * outHeight) {
            var r = Double(pixels[i * 3])
            var g = Double(pixels[i * 3 + 1])
            var b = Double(pixels[i * 3 + 2])
            if isHDR {
                r = toneMap(r)
                g = toneMap(g)
                b = toneMap(b)
            }
            rgba[i * 4] = UInt8(max(0, min(255, r * 255)))
            rgba[i * 4 + 1] = UInt8(max(0, min(255, g * 255)))
            rgba[i * 4 + 2] = UInt8(max(0, min(255, b * 255)))
            rgba[i * 4 + 3] = 255
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CGImage(width: outWidth, height: outHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: outWidth * 4, space: space,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let url = output.appendingPathComponent(name)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw ProbeError.metal("cannot create \(url.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ProbeError.metal("cannot write \(url.path)")
        }
    }

    private func toneMap(_ pq: Double) -> Double {
        let nits = Double(pqToNits(Float(pq)))
        let l = nits / 1000.0
        let mapped = l / (1.0 + l)
        return pow(mapped, 1.0 / 2.2)
    }

    private func pqToNits(_ e: Float) -> Float {
        let m1: Float = 0.1593017578125
        let m2: Float = 78.84375
        let c1: Float = 0.8359375
        let c2: Float = 18.8515625
        let c3: Float = 18.6875
        let p = pow(max(e, 0), 1.0 / m2)
        let n = max(p - c1, 0) / max(c2 - c3 * p, 0.0001)
        return 10000 * pow(n, 1.0 / m1)
    }
}
private func parseArguments() -> (input: URL, output: URL, scale: Float, limit: Int, stride: Int, pngEvery: Int, hdrLinear: Bool, strength: Float, cnn: String, temporal: Bool, rcasSharpness: Float, restore: RestoreMode?, restoreStrength: Float, casStrength: Float, repeatCount: Int)? {
    var args = Array(CommandLine.arguments.dropFirst())
    var input: String?
    var output: String?
    var scale: Float = 2.0
    var limit = 12
    var stride = 10
    var pngEvery = 1
    var hdrLinear = false
    var strength: Float = 0.75
    var cnn = "hq"
    var temporal = false
    var rcasSharpness: Float = 0.7
    var restore: RestoreMode?
    var restoreStrength: Float = 1.0
    var casStrength: Float = 0.5
    var repeatCount = 5
    while !args.isEmpty {
        let key = args.removeFirst()
        switch key {
        case "--input": input = args.first; if !args.isEmpty { args.removeFirst() }
        case "--output": output = args.first; if !args.isEmpty { args.removeFirst() }
        case "--scale":
            if let v = args.first, let n = Float(v) { scale = n; args.removeFirst() }
        case "--limit":
            if let v = args.first, let n = Int(v) { limit = n; args.removeFirst() }
        case "--stride":
            if let v = args.first, let n = Int(v) { stride = n; args.removeFirst() }
        case "--png-every":
            if let v = args.first, let n = Int(v) { pngEvery = max(0, n); args.removeFirst() }
        case "--strength":
            if let v = args.first, let n = Float(v) { strength = min(1, max(0, n)); args.removeFirst() }
        case "--spatial-hdr-linear": hdrLinear = true
        case "--cnn":
            if let v = args.first { cnn = v; args.removeFirst() }
        case "--temporal": temporal = true
        case "--rcas-sharpness":
            if let v = args.first, let n = Float(v) { rcasSharpness = min(1, max(0, n)); args.removeFirst() }
        case "--restore":
            if let v = args.first {
                guard let mode = RestoreMode(cli: v) else {
                    fputs("probe: invalid --restore \(v); use off|legacyClear|classic\n", stderr)
                    return nil
                }
                restore = mode
                args.removeFirst()
            }
        case "--restore-strength":
            if let v = args.first, let n = Float(v) {
                restoreStrength = min(1, max(0, n))
                args.removeFirst()
            }
        case "--cas-strength":
            if let v = args.first, let n = Float(v) {
                casStrength = min(1, max(0, n))
                args.removeFirst()
            }
        case "--repeat":
            if let v = args.first, let n = Int(v) { repeatCount = max(1, n); args.removeFirst() }
        default: break
        }
    }
    guard let input, let output else { return nil }
    return (URL(fileURLWithPath: input), URL(fileURLWithPath: output), scale, limit,
            max(1, stride), pngEvery, hdrLinear, strength, cnn, temporal, rcasSharpness,
            restore, restoreStrength, casStrength, repeatCount)
}

private let parsed = parseArguments()
guard let parsed else {
    print("usage: EnhancementProbe --input DIR --output DIR [--scale 2.0] [--limit 12] [--stride 10]")
    print("       EnhancementProbe --input DIR --output DIR --scale 1 --restore off|legacyClear|classic [--restore-strength 1.0] [--repeat 5]")
    print("       EnhancementProbe --input DIR --output DIR --scale 1 --restore classicClampedCas [--restore-strength 1.0] [--cas-strength 0.5] [--repeat 5]")
    exit(2)
}
do {
    let probe = try Probe(input: parsed.input, output: parsed.output, scale: parsed.scale,
                          limit: parsed.limit, stride: parsed.stride, pngEvery: parsed.pngEvery,
                          useHDRLinear: parsed.hdrLinear, strength: parsed.strength,
                          cnnPreset: parsed.cnn, temporal: parsed.temporal,
                          rcasSharpness: parsed.rcasSharpness, restore: parsed.restore,
                          restoreStrength: parsed.restoreStrength, casStrength: parsed.casStrength,
                          repeatCount: parsed.repeatCount)
    try probe.run()
} catch {
    fputs("probe: \(error)\n", stderr)
    exit(1)
}

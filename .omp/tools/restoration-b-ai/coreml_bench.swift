import Foundation
import CoreML
import CoreVideo
import Quartz

#if canImport(MachO)
import MachO
#endif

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

func deviceName(_ device: Any?) -> String {
    if let device = device as? MLComputeDevice {
        switch device {
        case .neuralEngine: return "neuralEngine"
        case .gpu: return "gpu"
        case .cpu: return "cpu"
        @unknown default: return "unknown"
        }
    }
    return "unknown"
}

func makePixelBuffer() -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    let attrs: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        kCVPixelBufferCGImageCompatibilityKey: false,
        kCVPixelBufferCGBitmapContextCompatibilityKey: false,
    ]
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault, 1920, 1080,
        UInt32(kCVPixelFormatType_32BGRA),
        attrs as CFDictionary, &pb)
    guard status == kCVReturnSuccess, let buffer = pb else {
        fatalError("CVPixelBufferCreate failed \(status)")
    }
    guard CVPixelBufferGetIOSurface(buffer) != nil else {
        fatalError("pixel buffer is not IOSurface-backed")
    }
    CVPixelBufferLockBaseAddress(buffer, [])
    if let base = CVPixelBufferGetBaseAddress(buffer) {
        memset(base, 0, CVPixelBufferGetDataSize(buffer))
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

@main
struct CoreMLBench {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            fatalError("usage: coreml_bench <model.mlmodelc> [all|ane] [iterations]")
        }
        let url = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath()
        let mode = args.count >= 3 ? args[2] : "all"
        let iterations = args.count >= 4 ? Int(args[4 - 1]) ?? 300 : 300

        let config = MLModelConfiguration()
        config.computeUnits = mode == "ane" ? .cpuAndNeuralEngine : .all

        let plan = try await MLComputePlan.load(contentsOf: url, configuration: config)
        var opLines: [String] = []
        let structure: MLModelStructure = plan.modelStructure
        if case let .program(program) = structure,
           let mainFunction = program.functions["main"] {
            for op in mainFunction.block.operations {
                let usage = plan.deviceUsage(for: op)
                let name = deviceName(usage?.preferred)
                opLines.append("\(op.operatorName)\t\(name)")
            }
        }
        let opText = opLines.joined(separator: "\n")
        try opText.write(to: URL(fileURLWithPath: "/tmp/omp-coreml-\(url.deletingPathExtension().lastPathComponent)-\(mode)-plan.txt"), atomically: true, encoding: .utf8)

        let model = try MLModel(contentsOf: url, configuration: config)
        let input = makePixelBuffer()
        let provider = try MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(pixelBuffer: input)])

        for _ in 0..<10 {
            _ = try await model.prediction(from: provider)
        }

        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        let startMemory = memoryMB()
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = try await model.prediction(from: provider)
            let end = DispatchTime.now().uptimeNanoseconds
            samples.append(Double(end - start) / 1e6)
        }
        let endMemory = memoryMB()
        let first = Array(samples.prefix(50))
        let last = Array(samples.suffix(50))
        let all = samples.sorted()
        let thermal = ProcessInfo.processInfo.thermalState.rawValue
        let name = url.deletingPathExtension().deletingPathExtension().lastPathComponent

        print("""
        {"backend":"coreml","model":"\(name)","mode":"\(mode)","iterations":\(iterations),"p50_ms":\(String(format: "%.3f", percentile(all, 0.5))),"p95_ms":\(String(format: "%.3f", percentile(all, 0.95))),"min_ms":\(String(format: "%.3f", all.first ?? -1)),"first50_median_ms":\(String(format: "%.3f", median(first))),"last50_median_ms":\(String(format: "%.3f", median(last))),"memory_start_mb":\(String(format: "%.1f", startMemory)),"memory_end_mb":\(String(format: "%.1f", endMemory)),"thermal_state":\(thermal),"operator_count":\(opLines.count)}
        """)
    }
}

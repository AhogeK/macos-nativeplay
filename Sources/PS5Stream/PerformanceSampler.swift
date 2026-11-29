// Cheap process-level performance counters for the HUD: CPU time, resident footprint
// and the Apple silicon chip name. Sampled once per second, never on the render path.

import Darwin
import IOKit
import QuartzCore
import Foundation

struct PerformanceSample {
    var cpuPercent: Double
    var gpuPercent: Double?
    var memoryMB: Double
    var systemFreeMB: Double
    var swapUsedMB: Double
}

final class PerformanceSampler {
    private var lastCPU: Double = 0
    private var lastAt: CFTimeInterval = 0

    static let chipName: String = {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return "Apple silicon"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else {
            return "Apple silicon"
        }
        return String(cString: buffer)
    }()

    func sample() -> PerformanceSample {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let now = CACurrentMediaTime()
        let percent: Double
        if lastAt > 0, now > lastAt {
            percent = max(0, (cpu - lastCPU) / (now - lastAt) * 100)
        } else {
            percent = 0
        }
        lastCPU = cpu
        lastAt = now

        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let memory = result == KERN_SUCCESS ? Double(vm.phys_footprint) / 1_048_576 : 0
        let pressure = Self.systemMemory()
        return PerformanceSample(cpuPercent: percent, gpuPercent: Self.gpuUtilization(),
                                 memoryMB: memory, systemFreeMB: pressure.free,
                                 swapUsedMB: pressure.swap)
    }

    private static func systemMemory() -> (free: Double, swap: Double) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let pageMB = Double(vm_kernel_page_size) / 1_048_576
        let free = result == KERN_SUCCESS
            ? Double(stats.free_count + stats.inactive_count) * pageMB : 0
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapResult = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)
        let swapMB = swapResult == 0 ? Double(swap.xsu_used) / 1_048_576 : 0
        return (free, swapMB)
    }

    /// IOAccelerator exposes the same "Device Utilization %" the Metal HUD reports.
    /// Multiple accelerator services can exist; use the busiest one.
    private static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IOAccelerator"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        var service = IOIteratorNext(iterator)
        while service != 0 {
            if let props = IORegistryEntryCreateCFProperty(
                service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                for key in ["Device Utilization %", "GPU Activity(%)", "Renderer Utilization %"] {
                    if let n = props[key] as? NSNumber {
                        best = max(best ?? 0, n.doubleValue)
                    }
                }
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return best
    }
}

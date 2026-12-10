import Foundation
import Darwin.Mach

/// CPU utilisation from the kernel's per-core tick counters.
public enum CPUUsage {
    private struct Ticks {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64
    }

    private static var previous: Ticks?

    /// Busy percentage (0...100) since the previous call, or nil on the first call (no baseline yet).
    public static func sample() -> Double? {
        guard let now = read() else { return nil }
        defer { previous = now }
        guard let before = previous else { return nil }
        let busy = Double(Self.delta(now.user, before.user) + Self.delta(now.system, before.system)
                            + Self.delta(now.nice, before.nice))
        let total = busy + Double(Self.delta(now.idle, before.idle))
        guard total > 0 else { return nil }
        return min(max(busy / total * 100, 0), 100)
    }

    private static func delta(_ now: UInt64, _ before: UInt64) -> UInt64 {
        now >= before ? now - before : 0
    }

    private static func read() -> Ticks? {
        var coreCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: natural_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &coreCount, &info, &infoCount) == KERN_SUCCESS,
              let ticks = info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: ticks),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        var t = Ticks(user: 0, system: 0, idle: 0, nice: 0)
        for core in 0..<Int(coreCount) {
            let base = core * Int(CPU_STATE_MAX)
            t.user += UInt64(ticks[base + Int(CPU_STATE_USER)])
            t.system += UInt64(ticks[base + Int(CPU_STATE_SYSTEM)])
            t.idle += UInt64(ticks[base + Int(CPU_STATE_IDLE)])
            t.nice += UInt64(ticks[base + Int(CPU_STATE_NICE)])
        }
        return t
    }
}

/// RAM utilisation matching Activity Monitor's "Memory Used" (App + Wired + Compressed).
public enum RAMUsage {
    /// Used physical memory percentage (0...100), or nil if host VM stats cannot be read.
    public static func read() -> Double? {
        let total = ProcessInfo.processInfo.physicalMemory
        guard total > 0 else { return nil }

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }

        let internalPages = UInt64(stats.internal_page_count)
        let purgeablePages = UInt64(stats.purgeable_count)
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0
        let wiredPages = UInt64(stats.wire_count)
        let compressedPages = UInt64(stats.compressor_page_count)

        let usedBytes = (appPages + wiredPages + compressedPages) * UInt64(vm_kernel_page_size)
        return min(max(Double(usedBytes) / Double(total) * 100, 0), 100)
    }
}

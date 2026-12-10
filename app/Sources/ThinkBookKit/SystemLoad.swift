import Foundation
import IOKit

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

/// GPU utilisation from the accelerator's own performance statistics.
public enum GPUUsage {
    private static let utilizationKeys = ["Device Utilization %", "GPU Activity(%)", "GPU Core Utilization"]

    /// Busy percentage (0...100) of the busiest accelerator, or nil when none reports it.
    public static func read() -> Double? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var busiest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any],
                  let stats = dict["PerformanceStatistics"] as? [String: Any] else { continue }
            for key in utilizationKeys {
                if let value = (stats[key] as? NSNumber)?.doubleValue {
                    busiest = max(busiest ?? 0, value)
                    break
                }
            }
        }
        return busiest.map { min(max($0, 0), 100) }
    }
}

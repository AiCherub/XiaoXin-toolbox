import Foundation

/// The kernel's per-interface byte counters, used to derive the system's total upload/download rate.
///
/// Every interface except loopback is counted, so the rate is the machine's whole throughput.
/// (Traffic that goes through a VPN is seen on both the tunnel and the physical link it runs
/// over, and so is counted twice.)
public struct NetworkCounters: Equatable, Sendable {
    public struct Interface: Equatable, Sendable {
        public var bytesIn: UInt32
        public var bytesOut: UInt32

        public init(bytesIn: UInt32, bytesOut: UInt32) {
            self.bytesIn = bytesIn
            self.bytesOut = bytesOut
        }
    }

    /// Keyed by interface name, because the counters are per interface: one that is recreated
    /// (Wi-Fi toggled, VPN connected) starts again from zero.
    public var interfaces: [String: Interface]

    public init(interfaces: [String: Interface]) {
        self.interfaces = interfaces
    }

    /// Total bytes received/sent since an earlier reading. Interfaces that are new since then
    /// have no baseline and contribute nothing until the next reading.
    public func delta(since previous: NetworkCounters) -> (bytesIn: UInt64, bytesOut: UInt64) {
        var bytesIn: UInt64 = 0
        var bytesOut: UInt64 = 0
        for (name, now) in interfaces {
            guard let old = previous.interfaces[name] else { continue }
            bytesIn += Self.delta(now.bytesIn, old.bytesIn)
            bytesOut += Self.delta(now.bytesOut, old.bytesOut)
        }
        return (bytesIn, bytesOut)
    }

    /// The counters are 32-bit and wrap at 4 GB. A drop is a wrap only when the old value was
    /// near the top (which takes more than 16 Gbit/s to reach within a one-second sample);
    /// otherwise the interface was reset, and nothing is counted.
    private static func delta(_ new: UInt32, _ old: UInt32) -> UInt64 {
        if new >= old { return UInt64(new - old) }
        guard old > UInt32.max / 2 else { return 0 }
        return UInt64(UInt32.max - old) + 1 + UInt64(new)
    }

    /// Reads every non-loopback interface's counters.
    public static func read() -> NetworkCounters? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var interfaces: [String: Interface] = [:]
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = ifa.ifa_data, let name = ifa.ifa_name else { continue }
            if ifa.ifa_flags & UInt32(IFF_LOOPBACK) != 0 { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            interfaces[String(cString: name)] = Interface(bytesIn: stats.ifi_ibytes, bytesOut: stats.ifi_obytes)
        }
        return NetworkCounters(interfaces: interfaces)
    }
}

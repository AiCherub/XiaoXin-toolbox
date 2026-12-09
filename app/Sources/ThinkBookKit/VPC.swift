import Foundation
import IOKit

/// Raw access to ThinkBookVPC.kext. Values must match kext/ThinkBookVPC.hpp.
public enum VPCMethod: UInt32, CaseIterable, Sendable {
    case GBMD = 0, SBMC = 1, HALS = 2, SALS = 3, DYTC = 4, KBLC = 5, WMSK = 6

    public var name: String { String(describing: self) }
}

public enum VPCError: Error, CustomStringConvertible {
    case driverNotLoaded
    case openFailed(kern_return_t)
    case callFailed(VPCMethod, UInt32, kern_return_t)
    case unsupported(String)
    case ecReadFailed(kern_return_t)

    public var description: String {
        switch self {
        case .driverNotLoaded:
            return L("ThinkBookVPC.kext is not loaded (or the VPC2004 ACPI device is not exposed).")
        case .openFailed(let kr):
            return L("Could not open the driver (%@). Your macOS account must be an administrator.", hex(kr))
        case .callFailed(let m, let arg, let kr):
            if kr == IOErr.unsupported { return L("%@ is not implemented by this firmware.", m.name) }
            if kr == IOErr.badArgument { return L("%@(%@) was refused by the driver whitelist.", m.name, hex(arg)) }
            return L("%@(%@) failed (%@).", m.name, hex(arg), hex(kr))
        case .ecReadFailed(let kr):
            return L("Could not read the EC (%@). ThinkBookVPC 1.2.0 or newer is needed.", hex(kr))
        case .unsupported(let what):
            return L("%@ is not supported on this machine.", what)
        }
    }
}

/// IOReturn values are function-like C macros that Swift does not import.
enum IOErr {
    static let badArgument = kern_return_t(bitPattern: 0xE000_02C2)
    static let unsupported = kern_return_t(bitPattern: 0xE000_02C7)
}

func hex<T: BinaryInteger>(_ v: T) -> String { "0x" + String(UInt32(truncatingIfNeeded: v), radix: 16, uppercase: true) }

public final class VPCConnection {
    private var connect: io_connect_t = 0

    public init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("local_thinkbook_VPC"))
        guard service != 0 else { throw VPCError.driverNotLoaded }
        defer { IOObjectRelease(service) }
        let kr = IOServiceOpen(service, mach_task_self_, 0, &connect)
        guard kr == KERN_SUCCESS else { throw VPCError.openFailed(kr) }
    }

    deinit {
        if connect != 0 { IOServiceClose(connect) }
    }

    @discardableResult
    public func call(_ method: VPCMethod, _ arg: UInt32 = 0) throws -> UInt32 {
        var input: [UInt64] = [UInt64(method.rawValue), UInt64(arg)]
        var output: UInt64 = 0
        var count: UInt32 = 1
        let kr = IOConnectCallScalarMethod(connect, 0, &input, 2, &output, &count)
        guard kr == KERN_SUCCESS else { throw VPCError.callFailed(method, arg, kr) }
        return UInt32(truncatingIfNeeded: output)
    }

    /// A copy of the EC's 256-byte RAM (kext 1.2.0+; ThinkBook MMIO or Compal PMC2 ECF2).
    /// Read-only; the kext refuses if the layout doesn't match this laptop.
    public func readEC() throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 256)
        var size = buf.count
        let kr = buf.withUnsafeMutableBytes {
            IOConnectCallStructMethod(connect, 2, nil, 0, $0.baseAddress, &size)
        }
        guard kr == KERN_SUCCESS else { throw VPCError.ecReadFailed(kr) }
        return Array(buf.prefix(size))
    }

    /// Raw sensor snapshot from kext 1.5.0+ (selector 3, matches TBSensorSnapshot in ThinkBookVPC.hpp).
    /// Kext 1.5.0 returns 16 bytes (CPU/GPU/Fan1/Fan2); kext 1.6.0+ returns 32 bytes (+MB/Charger/BattV/BattI).
    public struct RawSensorSnapshot: Sendable {
        public static let flagCpuTemp: UInt32     = 1 << 0
        public static let flagGpuTemp: UInt32     = 1 << 1
        public static let flagFan1: UInt32        = 1 << 2
        public static let flagFan2: UInt32        = 1 << 3
        public static let flagMbTemp: UInt32      = 1 << 4
        public static let flagChargerTemp: UInt32 = 1 << 5
        public static let flagBattVolt: UInt32    = 1 << 6
        public static let flagBattCurr: UInt32    = 1 << 7

        public var flags: UInt32
        public var cpuTempC: Int32
        public var gpuTempC: Int32
        public var fan1RPM: UInt16
        public var fan2RPM: UInt16
        public var mbTempC: Int32
        public var chargerTempC: Int32
        public var battVoltageMV: Int32
        public var battCurrentMA: Int32
    }

    /// Lightweight read-only sensor snapshot (kext 1.5.0+). Supports both ThinkBook 16p G4 MMIO
    /// and Compal IT8227E PMC2 (XiaoXin Pro 13 IML / S540-13IML) exact 1-RPM dual fans.
    public func readSensors() throws -> RawSensorSnapshot {
        var buf = [UInt8](repeating: 0, count: 32)
        var size = buf.count
        var kr = buf.withUnsafeMutableBytes {
            IOConnectCallStructMethod(connect, 3, nil, 0, $0.baseAddress, &size)
        }
        // Kext 1.5.0 checks structureOutputSize >= 16 and writes 16 bytes; retry 16B if older kext rejected 32B.
        if kr != KERN_SUCCESS {
            size = 16
            kr = buf.withUnsafeMutableBytes {
                IOConnectCallStructMethod(connect, 3, nil, 0, $0.baseAddress, &size)
            }
        }
        guard kr == KERN_SUCCESS, size >= 16 else { throw VPCError.ecReadFailed(kr) }
        func u32(_ o: Int) -> UInt32 {
            UInt32(buf[o]) | (UInt32(buf[o + 1]) << 8) | (UInt32(buf[o + 2]) << 16) | (UInt32(buf[o + 3]) << 24)
        }
        func u16(_ o: Int) -> UInt16 {
            UInt16(buf[o]) | (UInt16(buf[o + 1]) << 8)
        }
        return RawSensorSnapshot(
            flags: u32(0),
            cpuTempC: Int32(bitPattern: u32(4)),
            gpuTempC: Int32(bitPattern: u32(8)),
            fan1RPM: u16(12),
            fan2RPM: u16(14),
            mbTempC: size >= 20 ? Int32(bitPattern: u32(16)) : 0,
            chargerTempC: size >= 24 ? Int32(bitPattern: u32(20)) : 0,
            battVoltageMV: size >= 28 ? Int32(bitPattern: u32(24)) : 0,
            battCurrentMA: size >= 32 ? Int32(bitPattern: u32(28)) : 0
        )
    }

    /// Reads real hardware touchpad enable state via VPCR(0x1B) (kext 1.6.0+).
    /// Returns true when enabled, false when disabled, or nil if unsupported by kext/firmware.
    public func readTouchpadEnabled() -> Bool? {
        var output: UInt64 = 0
        var count: UInt32 = 1
        let kr = IOConnectCallScalarMethod(connect, 4, nil, 0, &output, &count)
        guard kr == KERN_SUCCESS, count == 1 else { return nil }
        return output != 0
    }

    /// Queries (op=0) or sets (op=1, level 0..2) Compal IT8227E 3-level keyboard backlight (kext 1.6.0+).
    /// Returns the level (0=off, 1=low, 2=high) or nil if unavailable (auto-fallback to 2-level SALS).
    public func compalKbdBacklight(op: UInt32, level: UInt32 = 0) -> UInt32? {
        var input: [UInt64] = [UInt64(op), UInt64(level)]
        var output: UInt64 = 0
        var count: UInt32 = 1
        let kr = IOConnectCallScalarMethod(connect, 5, &input, 2, &output, &count)
        guard kr == KERN_SUCCESS, count == 1 else { return nil }
        return UInt32(truncatingIfNeeded: output)
    }

    /// Active EC backend reported by ThinkBookVPC.kext ("mmio", "compal-pmc2", "none"), if published.
    public func ecMode() -> String? {
        registryProperties(of: "local_thinkbook_VPC")?["ECMode"] as? String
    }

    /// Active keyboard backlight backend ("acpi-kblc", "compal-i2ec-d2", "compal-smfi-200", "sals-2level").
    public func kbdBacklightMode() -> String? {
        registryProperties(of: "local_thinkbook_VPC")?["KbdBacklightMode"] as? String
    }

    /// True when the ACPI VPC2004 device exposes VPCR/VPCW (IdeaPad/XiaoXin bitmask events).
    public func hasVPCR() -> Bool {
        (registryProperties(of: "local_thinkbook_VPC")?["HasVPCR"] as? NSNumber)?.boolValue ?? false
    }

    public func has(_ method: VPCMethod) -> Bool {
        var input: [UInt64] = [UInt64(method.rawValue)]
        var output: UInt64 = 0
        var count: UInt32 = 1
        let kr = IOConnectCallScalarMethod(connect, 1, &input, 1, &output, &count)
        return kr == KERN_SUCCESS && output == 1
    }
}

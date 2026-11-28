import Foundation
import IOKit

/// Battery and machine info read straight from the IORegistry (no kext needed).
/// Battery values come from AppleSmartBattery, which on a Hackintosh is published by
/// SMCBatteryManager (VirtualSMC) or an equivalent.
public struct BatteryInfo: Sendable, Equatable {
    public var percent: Int?
    public var isCharging: Bool?
    public var externalConnected: Bool?
    public var cycleCount: Int?
    public var designCapacity: Int?
    public var maxCapacity: Int?
    public var temperatureC: Double?
    public var voltageMV: Int?
    public var amperageMA: Int?

    public var healthPercent: Int? {
        guard let d = designCapacity, let m = maxCapacity, d > 0 else { return nil }
        return Int((Double(m) / Double(d) * 100).rounded())
    }

    public var watts: Double? {
        guard let v = voltageMV, let a = amperageMA else { return nil }
        return Double(v) * Double(a) / 1_000_000
    }

    public static func read() -> BatteryInfo? {
        guard let p = registryProperties(of: "AppleSmartBattery") else { return nil }
        func int(_ k: String) -> Int? { (p[k] as? NSNumber)?.intValue }
        var b = BatteryInfo()
        let current = int("AppleRawCurrentCapacity") ?? int("CurrentCapacity")
        let max = int("AppleRawMaxCapacity") ?? int("MaxCapacity")
        if let c = current, let m = max, m > 100 {
            b.percent = Int((Double(c) / Double(m) * 100).rounded())
        } else {
            b.percent = int("CurrentCapacity")
        }
        b.isCharging = (p["IsCharging"] as? NSNumber)?.boolValue
        b.externalConnected = (p["ExternalConnected"] as? NSNumber)?.boolValue
        b.cycleCount = int("CycleCount")
        b.designCapacity = int("DesignCapacity")
        b.maxCapacity = (max ?? 0) > 100 ? max : nil
        if let t = int("Temperature") { b.temperatureC = Double(t) / 100 }
        b.voltageMV = int("Voltage")
        // Amperage is a signed value that IOKit often stores as an unsigned 64-bit number.
        if let a = p["Amperage"] as? NSNumber { b.amperageMA = Int(Int32(truncatingIfNeeded: a.int64Value)) }
        return b
    }
}

public struct MachineInfo: Sendable {
    public var model: String
    public var firmware: String?

    public static func read() -> MachineInfo {
        var model = sysctlString("hw.model") ?? "Unknown"
        var fw: String?
        if let p = registryProperties(of: "IOPlatformExpertDevice") {
            if let d = p["product-name"] as? Data, let s = String(data: d, encoding: .utf8) {
                model = s.trimmingCharacters(in: .controlCharacters)
            }
        }
        // OpenCore exposes the real SMBIOS through its NVRAM GUID when ExposeSensitiveData allows it.
        if let p = registryEntryProperties(path: "IODeviceTree:/options"),
           let d = p["4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:oem-product"] as? Data,
           let s = String(data: d, encoding: .utf8) {
            model = s.trimmingCharacters(in: .controlCharacters)
        }
        if let p = registryEntryProperties(path: "IODeviceTree:/options"),
           let d = p["4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:opencore-version"] as? Data {
            fw = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
        }
        return MachineInfo(model: model, firmware: fw)
    }
}

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
    return String(cString: buf)
}

func registryProperties(of className: String) -> [String: Any]? {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
    guard svc != 0 else { return nil }
    defer { IOObjectRelease(svc) }
    return properties(of: svc)
}

func registryEntryProperties(path: String) -> [String: Any]? {
    let e = IORegistryEntryFromPath(kIOMainPortDefault, path)
    guard e != 0 else { return nil }
    defer { IOObjectRelease(e) }
    return properties(of: e)
}

private func properties(of entry: io_registry_entry_t) -> [String: Any]? {
    var props: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
    return dict
}

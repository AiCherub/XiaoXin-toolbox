import Foundation
import IOKit

/// Static battery identity decoded from Compal ECF2 RAM (XiaoXin Pro 13 IML / CLEC36WW).
/// Cached once at connect so we don't repeatedly dump 256 bytes of EC RAM.
public struct ECBatteryIdentity: Sendable, Equatable {
    public var manufacturer: String?
    public var model: String?
    public var chemistry: String?
    public var manufactureDate: String?

    public init?(compalEC b: [UInt8]) {
        guard b.count >= 0xA6 else { return nil }

        func ascii(_ range: Range<Int>) -> String? {
            let bytes = b[range].prefix { $0 != 0 && $0 != 0xFF }
            guard let s = String(bytes: bytes, encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !s.isEmpty else { return nil }
            return s
        }

        // B1MA (0x80..0x87): raw vendor tag (e.g. "SMP\02019", "LGC\02019", "Celxpert", "Sunwoda").
        if let rawVendor = ascii(0x80..<0x88) {
            switch rawVendor.uppercased() {
            case let v where v.hasPrefix("SMP"): manufacturer = "Simplo"
            case let v where v.hasPrefix("LGC"): manufacturer = "LGC"
            case let v where v.hasPrefix("CPT") || v.hasPrefix("CELXPERT"): manufacturer = "Celxpert"
            case let v where v.hasPrefix("SWD") || v.hasPrefix("SUNWODA"): manufacturer = "Sunwoda"
            case let v where v.hasPrefix("BYD"): manufacturer = "BYD"
            case let v where v.hasPrefix("ATL"): manufacturer = "ATL"
            default: manufacturer = rawVendor
            }
        }
        // B1DN (0x88..0x8F): battery model (e.g. "L19M3PD3").
        model = ascii(0x88..<0x90)
        // B1CH (0x90..0x93): battery chemistry (e.g. "LiP", "LION").
        chemistry = ascii(0x90..<0x94)
        // B1DT (0xA0..0xA1): SBS 1.1 bit-packed ManufactureDate: (year-1980)<<9 | month<<5 | day.
        let rawDate = UInt16(b[0xA0]) | (UInt16(b[0xA1]) << 8)
        if rawDate != 0 && rawDate != 0xFFFF {
            let year = 1980 + Int((rawDate >> 9) & 0x7F)
            let month = Int((rawDate >> 5) & 0x0F)
            let day = Int(rawDate & 0x1F)
            if (2000...2099).contains(year), (1...12).contains(month), (1...31).contains(day) {
                manufactureDate = String(format: "%04d-%02d-%02d", year, month, day)
            }
        }

        if manufacturer == nil && model == nil && chemistry == nil && manufactureDate == nil {
            return nil
        }
    }
}

/// Battery and machine info read from the IORegistry (AppleSmartBattery) and optionally enriched
/// with direct EC telemetry (accurate vendor/model/chemistry/manufacture date/voltage/current).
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
    public var manufacturer: String?
    public var model: String?
    public var chemistry: String?
    public var manufactureDate: String?

    public var healthPercent: Int? {
        guard let d = designCapacity, let m = maxCapacity, d > 0 else { return nil }
        return Int((Double(m) / Double(d) * 100).rounded())
    }

    public var watts: Double? {
        guard let v = voltageMV, let a = amperageMA else { return nil }
        return Double(v) * Double(a) / 1_000_000
    }

    public mutating func enrich(identity: ECBatteryIdentity?, sensors: Sensors?) {
        if let id = identity {
            if let v = id.manufacturer { manufacturer = v }
            if let v = id.model { model = v }
            if let v = id.chemistry { chemistry = v }
            if let v = id.manufactureDate { manufactureDate = v }
        }
        // Prefer direct EC B1VT / B1CR when present: DSDT _BST multiplies current by voltage into mW,
        // which can cause AppleSmartBattery's Amperage to report scaled mW instead of true mA.
        if let v = sensors?.battVoltageMV { voltageMV = v }
        if let a = sensors?.battCurrentMA { amperageMA = a }
    }

    public static func read(identity: ECBatteryIdentity? = nil, sensors: Sensors? = nil) -> BatteryInfo? {
        guard let p = registryProperties(of: "AppleSmartBattery") else { return nil }
        func int(_ k: String) -> Int? { (p[k] as? NSNumber)?.intValue }
        func str(_ k: String) -> String? {
            guard let s = (p[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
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
        b.manufacturer = str("Manufacturer")
        if let dev = str("DeviceName"), dev != "BASE-BAT" { b.model = dev }
        b.enrich(identity: identity, sensors: sensors)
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

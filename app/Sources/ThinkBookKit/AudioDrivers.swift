import Foundation
import IOKit

// Status detection for the two companion audio drivers:
//   https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Speakers
//   https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Microphone
// Everything here is read-only and runs as the logged-in user.

// MARK: - IORegistry helpers

enum Registry {
    static func search(_ key: String) -> Any? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        return IORegistryEntrySearchCFProperty(root, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                               IOOptionBits(kIORegistryIterateRecursively))
    }

    static func properties(_ entry: io_registry_entry_t) -> [String: Any] {
        var dict: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &dict, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = dict?.takeRetainedValue() as? [String: Any] else { return [:] }
        return d
    }

    static func properties(ofClass cls: String) -> [String: Any]? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(cls))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        return properties(s)
    }

    /// Properties of the PCI device whose registry name is `name` (e.g. "HDEF").
    static func pciDevice(named name: String) -> [String: Any]? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPCIDevice"), &it) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            var buf = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(s, &buf)
            if String(cString: buf) == name { return properties(s) }
        }
        return nil
    }

    static func nvram(_ key: String) -> Data? {
        let options = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/options")
        guard options != 0 else { return nil }
        defer { IOObjectRelease(options) }
        return IORegistryEntryCreateCFProperty(options, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data
    }

    static func le32(_ v: Any?) -> UInt32? {
        if let n = v as? NSNumber { return n.uint32Value }
        guard let d = v as? Data, d.count >= 2 else { return nil }
        var r: UInt32 = 0
        for (i, b) in d.prefix(4).enumerated() { r |= UInt32(b) << (8 * UInt32(i)) }
        return r
    }
}

/// Versions of loaded kexts, by bundle identifier.
/// (IOKit's KextManagerCopyLoadedKextInfo isn't imported into Swift, so it's looked up at runtime.)
public func loadedKextVersions(_ ids: [String]) -> [String: String] {
    typealias Fn = @convention(c) (CFArray, CFArray?) -> Unmanaged<CFDictionary>?
    guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
          let sym = dlsym(h, "KextManagerCopyLoadedKextInfo") else { return [:] }
    let fn = unsafeBitCast(sym, to: Fn.self)
    guard let info = fn(ids as CFArray, ["CFBundleVersion"] as CFArray)?
        .takeRetainedValue() as? [String: [String: Any]] else { return [:] }
    return info.compactMapValues { $0["CFBundleVersion"] as? String }
}

// MARK: - Status model

public struct DriverCheck: Identifiable, Sendable {
    public enum State: Sendable { case ok, missing, warning, info }
    public let id = UUID()
    public let title: String
    public let detail: String
    public let state: State
    public init(_ title: String, _ detail: String, _ state: State) {
        self.title = title; self.detail = detail; self.state = state
    }
}

public struct SpeakerStatus: Sendable {
    public var codecSubsystem: UInt32?          // 0x17AA38AB on supported units
    public var alcLayout: UInt32?
    public var kexts: [String: String] = [:]    // bundle id -> loaded version
    public var amplifierStatus: String?
    public var detectedAmps: Int?
    public var calibration: String?
    public var voodooHDALoaded = false

    public static let supportedCodec: UInt32 = 0x17AA_38AB
    static let ids = ["as.vit9696.Lilu", "as.vit9696.AppleALC", "cn.laobamac.SimpleHDA",
                      "com.alexandred.VoodooI2C", "com.hoaugtr.CirrusAudioFixup", "org.voodoo.driver.VoodooHDA"]

    public static func read() -> SpeakerStatus {
        var s = SpeakerStatus()
        s.codecSubsystem = Registry.le32(Registry.search("IOHDACodecFunctionSubsystemID"))
        s.alcLayout = Registry.le32(Registry.pciDevice(named: "HDEF")?["alc-layout-id"])
        s.kexts = loadedKextVersions(ids)
        s.voodooHDALoaded = s.kexts["org.voodoo.driver.VoodooHDA"] != nil
        if let c = Registry.properties(ofClass: "CirrusAudioFixup") {
            s.amplifierStatus = c["Cirrus_Amplifier_Status"] as? String
            s.detectedAmps = (c["Cirrus_Detected_Amplifiers"] as? NSNumber)?.intValue
            s.calibration = c["Cirrus_Calibration_Status_i2c0"] as? String
        }
        return s
    }

    /// nil = unknown (no HDA driver loaded yet, so the codec ID can't be read in macOS).
    public var isSupportedHardware: Bool? {
        codecSubsystem.map { $0 == Self.supportedCodec }
    }

    public var isWorking: Bool {
        alcLayout == 66 && kexts["as.vit9696.AppleALC"] != nil && kexts["cn.laobamac.SimpleHDA"] != nil
            && ["READY", "PLAYING"].contains(amplifierStatus ?? "")
    }

    public var checks: [DriverCheck] {
        var c: [DriverCheck] = []
        switch codecSubsystem {
        case Self.supportedCodec?:
            c.append(.init(L("Audio codec %@", "17AA:38AB"), L("This laptop is supported"), .ok))
        case let v?:
            c.append(.init(L("Audio codec %@", String(format: "%04X:%04X", v >> 16, v & 0xFFFF)),
                           L("Not supported: the amplifier tuning is only for 17AA:38AB"), .missing))
        case nil:
            c.append(.init(L("Audio codec ID unknown"), L("No HDA driver loaded yet. Check SUBSYS_38AB17AA in Windows Device Manager"), .warning))
        }
        func kext(_ id: String, _ name: String) {
            if let v = kexts[id] { c.append(.init(name, L("Loaded, version %@", v), .ok)) }
            else { c.append(.init(name, L("Not loaded"), .missing)) }
        }
        kext("as.vit9696.Lilu", "Lilu")
        kext("as.vit9696.AppleALC", "AppleALC")
        c.append(alcLayout == 66 ? .init(L("Layout 66"), L("AppleALC is using layout %ld", 66), .ok)
                 : .init(L("Layout 66"), alcLayout.map { L("AppleALC is using layout %ld", $0) } ?? L("Not active"), .missing))
        kext("cn.laobamac.SimpleHDA", "SimpleHDA")
        kext("com.alexandred.VoodooI2C", "VoodooI2C")
        kext("com.hoaugtr.CirrusAudioFixup", L("Cirrus amplifier driver"))
        if let a = amplifierStatus {
            c.append(.init(L("Amplifiers"), a + (detectedAmps.map { L(", %ld found", $0) } ?? ""),
                           ["READY", "PLAYING"].contains(a) ? .ok : .warning))
        }
        if let cal = calibration {
            c.append(.init(L("Calibration"), cal.replacingOccurrences(of: "_", with: " ").lowercased(),
                           cal.hasPrefix("APPLIED") ? .ok : .warning))
        }
        if voodooHDALoaded {
            c.append(.init(L("VoodooHDA is loaded"), L("It conflicts with this setup; the installer blocks it"), .warning))
        }
        return c
    }
}

public struct MicStatus: Sendable {
    public var hdefDevice: UInt32?
    public var hdefSubsystem: UInt32?
    public var kextInstalled = false
    public var loadedVersion: String?
    public var autostartInstalled = false
    public var helperInstalled = false
    public var phase: String?
    public var published = false

    public static let bundleID = "local.thinkbook16p.SSTMicrophone"
    public static let kextPath = "/Library/Extensions/RazerSSTMicrophone.kext"
    public static let helperPath = "/Library/Application Support/ThinkBookDMIC/publish"
    public static let daemonPath = "/Library/LaunchDaemons/local.thinkbook16p.dmic-publish.plist"

    public static func read() -> MicStatus {
        var s = MicStatus()
        if let h = Registry.pciDevice(named: "HDEF") {
            s.hdefDevice = Registry.le32(h["device-id"])
            s.hdefSubsystem = Registry.le32(h["subsystem-id"])
        }
        let fm = FileManager.default
        s.kextInstalled = fm.fileExists(atPath: kextPath)
        s.helperInstalled = fm.isExecutableFile(atPath: helperPath)
        s.autostartInstalled = fm.fileExists(atPath: daemonPath)
        s.loadedVersion = loadedKextVersions([bundleID])[bundleID]
        if let p = Registry.properties(ofClass: "RazerSSTMicrophone") {
            s.phase = p["Phase"] as? String
            s.published = (p["PublishesAudioInput"] as? Bool) ?? false
        }
        return s
    }

    public var isSupportedHardware: Bool? {
        guard let d = hdefDevice, let sub = hdefSubsystem else { return nil }
        return (d & 0xFFFF) == 0x51CA && (sub & 0xFFFF) == 0x384D
    }

    public var isWorking: Bool { loadedVersion != nil && published }

    public var checks: [DriverCheck] {
        var c: [DriverCheck] = []
        switch isSupportedHardware {
        case true?: c.append(.init(L("Intel audio %@", "8086:51CA, 17AA:384D"), L("This laptop is supported"), .ok))
        case false?: c.append(.init(L("Intel audio %@", String(format: "%04X, subsystem %04X", (hdefDevice ?? 0) & 0xFFFF,
                                           (hdefSubsystem ?? 0) & 0xFFFF)), L("Not supported by this driver"), .missing))
        case nil: c.append(.init(L("Intel audio controller"), L("HDEF not found"), .missing))
        }
        c.append(kextInstalled ? .init(L("Driver installed"), "/Library/Extensions", .ok)
                 : .init(L("Driver installed"), L("Not installed"), .missing))
        c.append(loadedVersion.map { .init(L("Driver loaded"), L("Version %@", $0), .ok) }
                 ?? .init(L("Driver loaded"), kextInstalled ? L("Not loaded. Allow it in Privacy & Security, then restart") : L("Not loaded"),
                          kextInstalled ? .warning : .missing))
        c.append(autostartInstalled ? .init(L("Auto switch-on"), L("Turns the mic on about a minute after login"), .ok)
                 : .init(L("Auto switch-on"), L("Not set up"), .missing))
        if loadedVersion != nil {
            c.append(published ? .init(L("Microphone"), phase?.contains("Capture") == true || phase?.contains("Active") == true
                                           ? L("Recording now") : L("Available to apps"), .ok)
                     : .init(L("Microphone"), L("Not switched on yet"), .warning))
        }
        return c
    }
}

// MARK: - EFI partitions

public struct EFIPartition: Identifiable, Hashable, Sendable {
    public var id: String { device }
    public let device: String          // disk0s1
    public let volumeName: String
    public let mountPoint: String?
    public let isInternal: Bool
    public let isBootedFrom: Bool

    public init(device: String, volumeName: String, mountPoint: String?, isInternal: Bool, isBootedFrom: Bool) {
        self.device = device; self.volumeName = volumeName; self.mountPoint = mountPoint
        self.isInternal = isInternal; self.isBootedFrom = isBootedFrom
    }

    public var title: String {
        L("%@ (%@, %@)", volumeName.isEmpty ? "EFI" : volumeName, device, isInternal ? L("internal") : L("external"))
            + (isBootedFrom ? L(" — booted from") : "")
    }
    public var configURL: URL? {
        mountPoint.map { URL(fileURLWithPath: $0).appendingPathComponent("EFI/OC/config.plist") }
    }

    /// All EFI partitions on physical disks, with the one OpenCore booted from marked.
    public static func list() -> [EFIPartition] {
        guard let out = try? Shell.run("/usr/sbin/diskutil", ["list", "-plist", "physical"]),
              let plist = try? PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil) as? [String: Any],
              let disks = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }

        // OpenCore's boot-path, e.g. ...HD(1,GPT,<uuid>,...) or HD(1,MBR,0xF8CAAB7A,...)
        let bootPath = Registry.nvram("4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:boot-path")
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        var bootIndex: String?, bootScheme: String?, bootSig: String?
        if let r = bootPath.range(of: #"HD\((\d+),(GPT|MBR),([^,]+),"#, options: .regularExpression) {
            let parts = bootPath[r].dropFirst(3).dropLast().split(separator: ",").map(String.init)
            if parts.count == 3 { bootIndex = parts[0]; bootScheme = parts[1]; bootSig = parts[2] }
        }

        var result: [EFIPartition] = []
        for disk in disks {
            for p in disk["Partitions"] as? [[String: Any]] ?? [] {
                guard let dev = p["DeviceIdentifier"] as? String else { continue }
                // GPT EFI partitions, plus any mounted volume holding OpenCore (e.g. an MBR FAT32 USB stick)
                let isEFI = p["Content"] as? String == "EFI"
                let hasOC = (p["MountPoint"] as? String).map {
                    FileManager.default.fileExists(atPath: $0 + "/EFI/OC/config.plist") } ?? false
                guard isEFI || hasOC else { continue }
                let info = (try? Shell.run("/usr/sbin/diskutil", ["info", "-plist", dev]))
                    .flatMap { try? PropertyListSerialization.propertyList(from: Data($0.utf8), format: nil) as? [String: Any] } ?? [:]
                let mount = (info["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let uuid = (info["DiskUUID"] as? String ?? p["DiskUUID"] as? String ?? "").uppercased()
                let index = dev.split(separator: "s").last.map(String.init)
                var booted = false
                if bootScheme == "GPT", let sig = bootSig { booted = sig.uppercased() == uuid }
                if bootScheme == "MBR", let i = bootIndex { booted = i == index && !(info["Internal"] as? Bool ?? true) }
                result.append(EFIPartition(device: dev, volumeName: info["VolumeName"] as? String ?? (p["VolumeName"] as? String ?? ""),
                                           mountPoint: mount, isInternal: info["Internal"] as? Bool ?? false,
                                           isBootedFrom: booted))
            }
        }
        return result.sorted { ($0.isBootedFrom ? 0 : 1, $0.device) < ($1.isBootedFrom ? 0 : 1, $1.device) }
    }
}

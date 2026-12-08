import Foundation
import ThinkBookKit

let usage = """
tbctl — XiaoXin Toolbox command line

  tbctl status
  tbctl conservation on|off
  tbctl rapid on|off
  tbctl usb on|off
  tbctl fnlock on|off
  tbctl kbd off|low|high|auto
  tbctl perf saving|cooling|extreme
  tbctl raw GBMD|HALS|DYTC|KBLC|SBMC|SALS [hex-arg]   (driver whitelist still applies)
  tbctl keys                                    print Lenovo special-key codes as you press them (Ctrl-C to stop)
  tbctl led speaker|mic on|off                  set a mute-key light
  tbctl screenshot-keys [on|off]                F10 = area to clipboard (⌘⇧S), PrtSc (F13) = screenshot toolbar
  tbctl ec [watch [seconds]]                    EC RAM dump (kext 1.2+); watch highlights bytes that change
  tbctl drivers                                 speaker + microphone driver status, EFI partitions
  tbctl speakers-plan <config.plist> [out.plist] dry run of the speaker config merge
  tbctl speakers-install <mounted-EFI> [SimpleHDA.kext]   install the speaker drivers (asks for your password)
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func onOff(_ s: String?) -> Bool {
    switch s?.lowercased() {
    case "on", "1", "true", "yes": return true
    case "off", "0", "false", "no": return false
    default: fail(usage)
    }
}

func show(_ v: Bool?) -> String { v.map { $0 ? "on" : "off" } ?? "unsupported" }

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { fail(usage) }

// Driver helpers don't need the VPC driver.
func printChecks(_ title: String, _ checks: [DriverCheck]) {
    print(title)
    for c in checks {
        let mark: String
        switch c.state { case .ok: mark = "ok  "; case .missing: mark = "--  "; case .warning: mark = "!!  "; case .info: mark = "    " }
        print("  \(mark)\(c.title): \(c.detail)")
    }
}
if cmd == "screenshot-keys" {
    if let a = args.dropFirst().first { ScreenshotKeys.set(onOff(a)) }
    print("screenshot keys: \(ScreenshotKeys.isOn ? "on" : "off")")
    exit(0)
}
if cmd == "drivers" {
    printChecks("Speakers", SpeakerStatus.read().checks)
    printChecks("Microphone", MicStatus.read().checks)
    print("EFI partitions")
    for e in EFIPartition.list() { print("  \(e.title)\(e.mountPoint.map { " mounted at \($0)" } ?? " not mounted")") }
    exit(0)
}
if cmd == "speakers-plan" {
    guard args.count >= 2 else { fail(usage) }
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        guard let cfg = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { fail("not a dictionary") }
        let plan = try SpeakerInstaller.plan(cfg)
        print(plan.changes.isEmpty ? "No changes needed." : plan.changes.map { "- " + $0 }.joined(separator: "\n"))
        if args.count >= 3 {
            try PropertyListSerialization.data(fromPropertyList: plan.config, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: args[2]))
            print("Wrote \(args[2])")
        }
    } catch { fail("error: \(error)") }
    exit(0)
}

if cmd == "speakers-install" {
    guard args.count >= 2 else { fail(usage) }
    let mount = URL(fileURLWithPath: args[1]).standardizedFileURL.path
    let efi = EFIPartition.list().first { $0.mountPoint == mount }
        ?? EFIPartition(device: "?", volumeName: (mount as NSString).lastPathComponent, mountPoint: mount,
                        isInternal: false, isBootedFrom: false)
    let log: Log = { print($0) }
    do {
        let p = try SpeakerInstaller.prepare(efi: efi, simpleHDA: args.count > 2 ? URL(fileURLWithPath: args[2]) : nil, log: log)
        if p.changes.isEmpty && p.kextsToCopy.isEmpty { print("Nothing to change."); exit(0) }
        p.kextsToCopy.forEach { print("- Copy \($0)") }
        p.changes.forEach { print("- \($0)") }
        try SpeakerInstaller.apply(p, log: log)
    } catch { fail("error: \(error)") }
    exit(0)
}

let machine = MachineInfo.read()
let tb: ThinkBook
do { tb = try ThinkBook() } catch { fail("error: \(error)") }

do {
    switch cmd {
    case "status":
        let s = tb.readState()
        print("Machine           \(machine.model)")
        if let fw = machine.firmware { print("OpenCore          \(fw)") }
        print("Conservation      \(show(s.conservationMode))")
        print("Rapid charge      \(show(s.rapidCharge))")
        print("Always-on USB     \(show(s.alwaysOnUSB))")
        print("Fn lock           \(show(s.fnLock))")
        print("Kbd backlight     \(s.keyboardBacklight?.title ?? "unsupported")")
        print("Power mode        \(s.performanceMode?.title ?? "unsupported")\(s.dytcVersion.map { "  (DYTC v\($0))" } ?? "")")
        if let b = BatteryInfo.read() {
            print("Battery           \(b.percent.map { "\($0)%" } ?? "?")  health \(b.healthPercent.map { "\($0)%" } ?? "?")  cycles \(b.cycleCount.map(String.init) ?? "?")")
        }
        if let sensors = tb.readSensors() {
            if sensors.hasTemperature {
                let temps = [
                    sensors.cpuTempC.map { "CPU \($0)°C" },
                    sensors.gpuTempC.flatMap { $0 > 0 ? "GPU \($0)°C" : nil }
                ].compactMap { $0 }
                print("Temperature       \(temps.joined(separator: " · "))")
            }
            if sensors.hasFans {
                let fans = [
                    sensors.fan1RPM.map { "FAN1 " + ($0 == 0 ? "Off" : "\($0) rpm") },
                    sensors.fan2RPM.map { "FAN2 " + ($0 == 0 ? "Off" : "\($0) rpm") }
                ].compactMap { $0 }
                print("Fans              \(fans.joined(separator: " · "))")
            }
        }
        if let ecMode = tb.vpc.ecMode() {
            print("EC backend        \(ecMode)")
        }
        let raw = [("GBMD", s.rawGBMD), ("HALS", s.rawHALS), ("DYTC", s.rawDYTC)]
            .map { "\($0.0)=\($0.1.map { "0x" + String($0, radix: 16) } ?? "-")" }
        print("Raw               \(raw.joined(separator: " "))")
    case "conservation": try tb.setConservationMode(onOff(args.dropFirst().first))
    case "rapid": try tb.setRapidCharge(onOff(args.dropFirst().first))
    case "usb": try tb.setAlwaysOnUSB(onOff(args.dropFirst().first))
    case "fnlock": try tb.setFnLock(onOff(args.dropFirst().first))
    case "kbd":
        let map: [String: KeyboardBacklight] = ["off": .off, "low": .low, "high": .high, "auto": .auto]
        guard let a = args.dropFirst().first, let level = map[a] else { fail(usage) }
        try tb.setKeyboardBacklight(level)
    case "perf":
        let map: [String: PerformanceMode] = ["saving": .batterySaving, "cooling": .intelligentCooling,
                                              "balanced": .intelligentCooling, "extreme": .extremePerformance]
        guard let a = args.dropFirst().first, let mode = map[a] else { fail(usage) }
        try tb.setPerformanceMode(mode)
    case "keys":
        func listen(_ kind: KextEventListener.Kind, _ label: String) -> KextEventListener? {
            KextEventListener(kind) { code in
                if kind == .vpcBit {
                    let bit = (code >> 16) & 0xFFFF
                    let data = code & 0xFFFF
                    print(String(format: "%@ bit %u data 0x%02X", label, bit, data))
                } else {
                    print(label + String(format: " 0x%02X", code))
                }
                fflush(stdout)
            }
        }
        let listeners = [listen(.specialKey, "special key"), listen(.vpcBit, "VPC bit"),
                         listen(.vpc, "VPC event (WEID)"), listen(.gameZone, "GameZone event")].compactMap { $0 }
        guard !listeners.isEmpty else { fail("The ThinkBookVPC kext's event drivers are not loaded.") }
        if listeners.count < 3 { print("(VPC/WMI events need an updated ThinkBookVPC.kext in EFI)") }
        print("Press keys… (Ctrl-C to stop)"); fflush(stdout)
        withExtendedLifetime(listeners) { dispatchMain() }
    case "led":
        guard args.count == 3, ["speaker", "mic"].contains(args[1]) else { fail(usage) }
        let on = onOff(args[2])
        try tb.vpc.call(.WMSK, args[1] == "mic" ? (on ? 0x01 : 0x02) : (on ? 0x04 : 0x05))
    case "ec":
        var prev = try tb.vpc.readEC()
        let isCompal = tb.vpc.ecMode() == "compal-pmc2"
        // Named fields from DSDT: Compal CLEC36WW ECF2 (XiaoXin Pro 13 IML) or ThinkBook 16p G4 ERAX.
        let names: [Int: String] = isCompal
            ? [0x46: "GPUT", 0x47: "GPDT", 0x48: "CPUP", 0x57: "TSR1", 0x59: "TSR4", 0x5A: "RSEN",
               0x5E: "TSR3", 0x76: "B1DC_L", 0x77: "B1DC_H", 0xB4: "CTMP", 0xF2: "ITSC"]
            : [0x06: "FANS", 0x0D: "RTMP", 0x0E: "SBTS", 0x0F: "MPTS", 0x12: "FUSL", 0x13: "FUSH",
               0x2A: "FEPL", 0x2B: "FEPH", 0x36: "DGPU", 0x43: "ECTP", 0xA9: "THRT", 0xB0: "CPUT", 0xB1: "CPUS",
               0xB2: "PCHS", 0xB3: "GPUS", 0xB4: "GPUT", 0xB5: "SSDS", 0xB6: "PCHT", 0xB7: "CHIS", 0xFE: "FA2S"]
        let esc = "\u{1B}"
        func dump(_ b: [UInt8], changed: Set<Int>) {
            for row in stride(from: 0, to: b.count, by: 16) {
                var line = String(format: "%02X:", row)
                for i in row..<min(row + 16, b.count) {
                    line += changed.contains(i) ? " \(esc)[1;33m" + String(format: "%02X", b[i]) + "\(esc)[0m"
                                                : String(format: " %02X", b[i])
                }
                print(line)
            }
            print(names.keys.sorted().map { "\(names[$0]!)=\(b[$0])" }.joined(separator: " "))
            if let s = tb.readSensors(), s.hasFans {
                let fans = [
                    s.fan1RPM.map { "FAN1 \($0) rpm" },
                    s.fan2RPM.map { "FAN2 \($0) rpm" }
                ].compactMap { $0 }
                print("Fans: " + fans.joined(separator: " · "))
            }
        }
        guard args.dropFirst().first == "watch" else { dump(prev, changed: []); break }
        let secs = Double(args.dropFirst(2).first ?? "") ?? 1
        var everChanged = Set<Int>()
        while true {
            let cur = try tb.vpc.readEC()
            for i in cur.indices where cur[i] != prev[i] { everChanged.insert(i) }
            print("\(esc)[2J\(esc)[H" + "EC RAM, bytes that changed since start in yellow (Ctrl-C to stop)")
            dump(cur, changed: everChanged)
            fflush(stdout)
            prev = cur
            Thread.sleep(forTimeInterval: secs)
        }
    case "raw":
        guard args.count >= 2, let m = VPCMethod.allCases.first(where: { $0.name == args[1].uppercased() }) else { fail(usage) }
        let arg = args.count > 2 ? UInt32(args[2].replacingOccurrences(of: "0x", with: ""), radix: 16) ?? 0 : 0
        let r = try tb.vpc.call(m, arg)
        print("\(m.name)(0x\(String(arg, radix: 16))) = 0x\(String(r, radix: 16))")
    default:
        fail(usage)
    }
} catch {
    fail("error: \(error)")
}

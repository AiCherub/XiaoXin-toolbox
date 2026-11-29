import Foundation
import ThinkBookKit

let usage = """
tbctl — ThinkBook toolbox command line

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
        guard let listener = SpecialKeyListener(handler: { code in
            print(String(format: "special key 0x%02X", code)); fflush(stdout)
        }) else { fail("local_thinkbook_WMIU is not loaded (ThinkBookVPC 1.1 or newer is needed).") }
        print("Press the mute keys… (Ctrl-C to stop)"); fflush(stdout)
        withExtendedLifetime(listener) { dispatchMain() }
    case "led":
        guard args.count == 3, ["speaker", "mic"].contains(args[1]) else { fail(usage) }
        let on = onOff(args[2])
        try tb.vpc.call(.WMSK, args[1] == "mic" ? (on ? 0x01 : 0x02) : (on ? 0x04 : 0x05))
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

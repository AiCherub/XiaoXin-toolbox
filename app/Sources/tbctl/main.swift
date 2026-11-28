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

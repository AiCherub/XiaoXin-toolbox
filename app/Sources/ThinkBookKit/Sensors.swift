import Foundation
import IOKit

/// Motherboard/CPU/GPU/Charger temperatures, fan speeds, and live EC battery electrical readings,
/// combining ThinkBookVPC.kext EC sensors (ThinkBook 16p G4 MMIO or XiaoXin Pro 13 IML Compal PMC2)
/// with AppleSMC fallback.
public struct Sensors: Equatable, Sendable {
    public var mbTempC: Int?
    public var cpuTempC: Int?
    public var gpuTempC: Int?
    public var chargerTempC: Int?
    public var fan1RPM: Int?
    public var fan2RPM: Int?
    public var battVoltageMV: Int?
    public var battCurrentMA: Int?

    public var hasTemperature: Bool { mbTempC != nil || cpuTempC != nil || (gpuTempC ?? 0) > 0 }
    public var hasFans: Bool { fan1RPM != nil || fan2RPM != nil }
    public var isEmpty: Bool { !hasTemperature && !hasFans && chargerTempC == nil }

    // Legacy ThinkBook 16p Gen 4 ERAX (0xFE0B0400) offsets for kext 1.2.0–1.4.0.
    static let cpuTemp = 0xB0   // CPUT
    static let gpuTemp = 0xB4   // GPUT
    static let fan1 = 0x06      // FANS
    static let fan2 = 0xFE      // FA2S

    public init(mbTempC: Int? = nil, cpuTempC: Int? = nil, gpuTempC: Int? = nil, chargerTempC: Int? = nil,
                fan1RPM: Int? = nil, fan2RPM: Int? = nil, battVoltageMV: Int? = nil, battCurrentMA: Int? = nil) {
        self.mbTempC = mbTempC
        self.cpuTempC = cpuTempC
        self.gpuTempC = gpuTempC
        self.chargerTempC = chargerTempC
        self.fan1RPM = fan1RPM
        self.fan2RPM = fan2RPM
        self.battVoltageMV = battVoltageMV
        self.battCurrentMA = battCurrentMA
    }

    public init?(ec b: [UInt8]) {
        guard b.count >= 0x100 else { return nil }
        // 0 or 0xFF means the EC isn't reporting (e.g. while it's busy at boot).
        let cpu = Int(b[Self.cpuTemp]), gpu = Int(b[Self.gpuTemp])
        guard (1...120).contains(cpu) else { return nil }
        self.init(cpuTempC: cpu,
                  gpuTempC: (1...120).contains(gpu) ? gpu : nil,
                  fan1RPM: Int(b[Self.fan1]) * 100,
                  fan2RPM: Int(b[Self.fan2]) * 100)
    }

    public init?(raw: VPCConnection.RawSensorSnapshot) {
        let mb: Int? = (raw.flags & VPCConnection.RawSensorSnapshot.flagMbTemp != 0 && (1...120).contains(Int(raw.mbTempC)))
            ? Int(raw.mbTempC) : nil
        let cpu: Int? = (raw.flags & VPCConnection.RawSensorSnapshot.flagCpuTemp != 0 && (1...120).contains(Int(raw.cpuTempC)))
            ? Int(raw.cpuTempC) : nil
        let gpu: Int? = (raw.flags & VPCConnection.RawSensorSnapshot.flagGpuTemp != 0 && (1...120).contains(Int(raw.gpuTempC)))
            ? Int(raw.gpuTempC) : nil
        let chg: Int? = (raw.flags & VPCConnection.RawSensorSnapshot.flagChargerTemp != 0 && (1...120).contains(Int(raw.chargerTempC)))
            ? Int(raw.chargerTempC) : nil
        let f1: Int? = (raw.flags & VPCConnection.RawSensorSnapshot.flagFan1 != 0) ? Int(raw.fan1RPM) : nil
        let f2: Int? = (raw.flags & VPCConnection.RawSensorSnapshot.flagFan2 != 0) ? Int(raw.fan2RPM) : nil
        let bv: Int? = (raw.flags & VPCConnection.RawSensorSnapshot.flagBattVolt != 0 && (5000...25000).contains(Int(raw.battVoltageMV)))
            ? Int(raw.battVoltageMV) : nil
        let bc: Int? = (raw.flags & VPCConnection.RawSensorSnapshot.flagBattCurr != 0 && (-15000...15000).contains(Int(raw.battCurrentMA)))
            ? Int(raw.battCurrentMA) : nil
        let s = Sensors(mbTempC: mb, cpuTempC: cpu, gpuTempC: gpu, chargerTempC: chg,
                        fan1RPM: f1, fan2RPM: f2, battVoltageMV: bv, battCurrentMA: bc)
        guard !s.isEmpty else { return nil }
        self = s
    }

    /// Reads available CPU/GPU temperatures and fan speeds from AppleSMC (VirtualSMC / SMCProcessor).
    public static func readFromSMC() -> Sensors? {
        AppleSMCReader.read()
    }
}

extension ThinkBook {
    /// Reads temperature and fan sensors from ThinkBookVPC.kext (preferring the lightweight
    /// selector 3 on kext 1.5.0+/1.6.0+, falling back to EC RAM dump when needed),
    /// filling any missing fields from AppleSMC (e.g. SMCProcessor CPU temperature).
    public func readSensors() -> Sensors? {
        var result: Sensors
        let mode = vpc.ecMode()
        if let raw = try? vpc.readSensors(), let s = Sensors(raw: raw) {
            result = s
        } else if mode != "compal-pmc2", let ec = try? vpc.readEC(), let s = Sensors(ec: ec) {
            result = s
        } else {
            result = Sensors()
        }

        // Compatibility fallback on Compal PMC2 with kext 1.5.0 (before kext 1.6.0 adds MB/Charger/BattV/BattI
        // directly to selector 3): extract TSR3(0x5E), TSR4(0x59), B1VT(0x64..0x65), B1CR(0x66..0x67) from ECF2.
        if mode == "compal-pmc2",
           (result.mbTempC == nil || result.chargerTempC == nil || result.battVoltageMV == nil || result.battCurrentMA == nil),
           let ec = try? vpc.readEC(), ec.count >= 0xC0 {
            let tsr3 = Int(ec[0x5E])
            if result.mbTempC == nil && (1...120).contains(tsr3) { result.mbTempC = tsr3 }
            let tsr4 = Int(ec[0x59])
            if result.chargerTempC == nil && (1...120).contains(tsr4) { result.chargerTempC = tsr4 }
            let b1vt = Int(ec[0x64]) | (Int(ec[0x65]) << 8)
            if result.battVoltageMV == nil && (5000...25000).contains(b1vt) { result.battVoltageMV = b1vt }
            let b1cr = Int(Int16(bitPattern: UInt16(ec[0x66]) | (UInt16(ec[0x67]) << 8)))
            if result.battCurrentMA == nil && (-15000...15000).contains(b1cr) { result.battCurrentMA = b1cr }
        }

        if result.cpuTempC == nil || result.gpuTempC == nil || !result.hasFans,
           let smc = AppleSMCReader.read() {
            if result.cpuTempC == nil { result.cpuTempC = smc.cpuTempC }
            if result.gpuTempC == nil { result.gpuTempC = smc.gpuTempC }
            if !result.hasFans {
                result.fan1RPM = smc.fan1RPM
                result.fan2RPM = smc.fan2RPM
            }
        }
        return result.isEmpty ? nil : result
    }
}

// MARK: - Read-only AppleSMC sensor reader

/// Minimal read-only client for AppleSMC (VirtualSMC + SMCProcessor / fan plugins).
/// Uses an explicit 80-byte buffer matching x86_64 SMCKeyData_t layout.
private enum AppleSMCReader {
    private static let structSize = 80
    private static let offKey = 0
    private static let offDataSize = 28
    private static let offDataType = 32
    private static let offResult = 40
    private static let offData8 = 42
    private static let offBytes = 48

    private static let cmdReadBytes: UInt8 = 5
    private static let cmdReadKeyInfo: UInt8 = 9

    private static let typeSP78 = fourCC("sp78")
    private static let typeFPE2 = fourCC("fpe2")
    private static let typeFLT  = fourCC("flt ")
    private static let typeUI8  = fourCC("ui8 ")
    private static let typeUI16 = fourCC("ui16")

    static func read() -> Sensors? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }

        var conn: io_connect_t = 0
        guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(conn) }

        var s = Sensors()

        // CPU temperature: prefer package/die keys, fall back to hottest core.
        for key in ["TC0D", "TC0P", "TC0E", "TC0F", "TC0H"] {
            if let t = readTempC(conn, key) {
                s.cpuTempC = t
                break
            }
        }
        if s.cpuTempC == nil {
            let coreTemps = (1...8).compactMap { readTempC(conn, "TC\($0)C") }
            if let maxCore = coreTemps.max() { s.cpuTempC = maxCore }
        }

        // GPU temperature (only when a valid thermal diode reports > 0 °C).
        for key in ["TG0D", "TG0P", "TC0G"] {
            if let t = readTempC(conn, key) {
                s.gpuTempC = t
                break
            }
        }

        // Fans, if exposed by an SMC plugin.
        if let fnum = readUInt(conn, "FNum"), fnum > 0 {
            s.fan1RPM = readRPM(conn, "F0Ac")
            if fnum > 1 { s.fan2RPM = readRPM(conn, "F1Ac") }
        }

        return s.isEmpty ? nil : s
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        for b in s.utf8.prefix(4) { v = (v << 8) | UInt32(b) }
        return v
    }

    private static func writeU32LE(_ buf: inout [UInt8], at off: Int, _ v: UInt32) {
        buf[off]     = UInt8(truncatingIfNeeded: v)
        buf[off + 1] = UInt8(truncatingIfNeeded: v >> 8)
        buf[off + 2] = UInt8(truncatingIfNeeded: v >> 16)
        buf[off + 3] = UInt8(truncatingIfNeeded: v >> 24)
    }

    private static func readU32LE(_ buf: [UInt8], at off: Int) -> UInt32 {
        UInt32(buf[off]) | (UInt32(buf[off + 1]) << 8) | (UInt32(buf[off + 2]) << 16) | (UInt32(buf[off + 3]) << 24)
    }

    private static func call(_ conn: io_connect_t, _ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: structSize)
        var outSize = structSize
        let kr = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(conn, 2, inPtr.baseAddress, structSize, outPtr.baseAddress, &outSize)
            }
        }
        guard kr == KERN_SUCCESS, output[offResult] == 0 else { return nil }
        return output
    }

    private static func readKey(_ conn: io_connect_t, _ name: String) -> (type: UInt32, size: Int, bytes: [UInt8])? {
        let key = fourCC(name)
        var infoIn = [UInt8](repeating: 0, count: structSize)
        writeU32LE(&infoIn, at: offKey, key)
        infoIn[offData8] = cmdReadKeyInfo
        guard let infoOut = call(conn, infoIn) else { return nil }

        let dataSize = Int(readU32LE(infoOut, at: offDataSize))
        let dataType = readU32LE(infoOut, at: offDataType)
        guard dataSize > 0, dataSize <= 32 else { return nil }

        var readIn = [UInt8](repeating: 0, count: structSize)
        writeU32LE(&readIn, at: offKey, key)
        writeU32LE(&readIn, at: offDataSize, UInt32(dataSize))
        readIn[offData8] = cmdReadBytes
        guard let readOut = call(conn, readIn) else { return nil }

        return (dataType, dataSize, Array(readOut[offBytes..<(offBytes + dataSize)]))
    }

    private static func readTempC(_ conn: io_connect_t, _ name: String) -> Int? {
        guard let k = readKey(conn, name) else { return nil }
        let temp: Double
        if k.type == typeSP78 && k.size >= 2 {
            let raw = Int16(bitPattern: (UInt16(k.bytes[0]) << 8) | UInt16(k.bytes[1]))
            temp = Double(raw) / 256.0
        } else if k.type == typeFLT && k.size >= 4 {
            let bits = readU32LE(k.bytes, at: 0)
            temp = Double(Float(bitPattern: bits))
        } else {
            return nil
        }
        let rounded = Int(temp.rounded())
        return (1...120).contains(rounded) ? rounded : nil
    }

    private static func readUInt(_ conn: io_connect_t, _ name: String) -> Int? {
        guard let k = readKey(conn, name) else { return nil }
        if k.type == typeUI8 && k.size >= 1 { return Int(k.bytes[0]) }
        if k.type == typeUI16 && k.size >= 2 { return Int((UInt16(k.bytes[0]) << 8) | UInt16(k.bytes[1])) }
        return nil
    }

    private static func readRPM(_ conn: io_connect_t, _ name: String) -> Int? {
        guard let k = readKey(conn, name) else { return nil }
        let rpm: Double
        if k.type == typeFPE2 && k.size >= 2 {
            let raw = (UInt16(k.bytes[0]) << 8) | UInt16(k.bytes[1])
            rpm = Double(raw) / 4.0
        } else if k.type == typeFLT && k.size >= 4 {
            let bits = readU32LE(k.bytes, at: 0)
            rpm = Double(Float(bitPattern: bits))
        } else if k.type == typeUI16 && k.size >= 2 {
            rpm = Double((UInt16(k.bytes[0]) << 8) | UInt16(k.bytes[1]))
        } else {
            return nil
        }
        let rounded = Int(rpm.rounded())
        return (0...15000).contains(rounded) ? rounded : nil
    }
}

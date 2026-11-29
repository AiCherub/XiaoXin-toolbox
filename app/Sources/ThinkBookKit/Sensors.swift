import Foundation

/// CPU/GPU temperature and fan speeds from the EC's RAM (needs ThinkBookVPC 1.2.0+).
///
/// Offsets come from the DSDT field names (ERAX at 0xFE0B0400) and were confirmed on the
/// ThinkBook 16p Gen 4 with a full-load test: CPUT tracks the CPU die within seconds,
/// FANS/FA2S rise and fall with load. Fan values are taken to be in units of 100 RPM
/// (22 idle -> 41 under load); that unit is not yet checked against Windows.
public struct Sensors: Equatable, Sendable {
    public var cpuTempC: Int
    public var gpuTempC: Int
    public var fan1RPM: Int
    public var fan2RPM: Int

    static let cpuTemp = 0xB0   // CPUT
    static let gpuTemp = 0xB4   // GPUT
    static let fan1 = 0x06      // FANS
    static let fan2 = 0xFE      // FA2S

    public init(cpuTempC: Int, gpuTempC: Int, fan1RPM: Int, fan2RPM: Int) {
        self.cpuTempC = cpuTempC; self.gpuTempC = gpuTempC; self.fan1RPM = fan1RPM; self.fan2RPM = fan2RPM
    }

    public init?(ec b: [UInt8]) {
        guard b.count >= 0x100 else { return nil }
        // 0 or 0xFF means the EC isn't reporting (e.g. while it's busy at boot).
        let cpu = Int(b[Self.cpuTemp]), gpu = Int(b[Self.gpuTemp])
        guard (1...120).contains(cpu) else { return nil }
        self.init(cpuTempC: cpu, gpuTempC: (1...120).contains(gpu) ? gpu : 0,
                  fan1RPM: Int(b[Self.fan1]) * 100, fan2RPM: Int(b[Self.fan2]) * 100)
    }
}

extension ThinkBook {
    /// nil if the driver is older than 1.2.0 or refuses the EC read on this machine.
    public func readSensors() -> Sensors? {
        (try? vpc.readEC()).flatMap(Sensors.init(ec:))
    }
}

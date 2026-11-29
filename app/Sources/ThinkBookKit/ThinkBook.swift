import Foundation

/// The Vantage features, implemented on top of the VPC2004 ACPI methods.
/// Bit layouts: see docs/vantage-reverse-engineering.md.
public enum PerformanceMode: String, CaseIterable, Identifiable, Sendable {
    case batterySaving, intelligentCooling, extremePerformance
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .batterySaving: return L("Battery Saving")
        case .intelligentCooling: return L("Intelligent Cooling")
        case .extremePerformance: return L("Extreme Performance")
        }
    }

    public var symbol: String {
        switch self {
        case .batterySaving: return "leaf"
        case .intelligentCooling: return "wind"
        case .extremePerformance: return "bolt"
        }
    }
}

public enum KeyboardBacklight: UInt32, CaseIterable, Identifiable, Sendable {
    case off = 0, low = 1, high = 2, auto = 3
    public var id: UInt32 { rawValue }
    public var title: String {
        switch self {
        case .off: return L("Off")
        case .low: return L("Low")
        case .high: return L("High")
        case .auto: return L("Auto")
        }
    }
}

public struct ToolboxState: Sendable, Equatable {
    public var conservationMode: Bool?
    public var rapidCharge: Bool?
    public var fnLock: Bool?
    public var alwaysOnUSB: Bool?
    public var keyboardBacklight: KeyboardBacklight?
    public var keyboardBacklightLevels: [KeyboardBacklight] = []
    public var performanceMode: PerformanceMode?
    public var dytcVersion: Int?
    public var rawGBMD: UInt32?
    public var rawHALS: UInt32?
    public var rawDYTC: UInt32?

    public init() {}
}

public final class ThinkBook {
    public let vpc: VPCConnection

    // GBMD bits
    static let bmRapidCharge: UInt32 = 1 << 2
    static let bmConservation: UInt32 = 1 << 5
    // HALS bits
    static let halsKbdSupport: UInt32 = 1 << 4
    static let halsKbdOn: UInt32 = 1 << 5
    static let halsUsbSupport: UInt32 = 1 << 6
    static let halsUsbOn: UInt32 = 1 << 7
    static let halsFnLockSupport: UInt32 = 1 << 9
    static let halsFnLockOn: UInt32 = 1 << 10
    // DYTC
    static let dytcQuery: UInt32 = 0
    static let dytcGet: UInt32 = 2
    static let dytcReset: UInt32 = 0x1FF
    static let dytcFuncCQL: UInt32 = 0x1
    static let dytcFuncMMC: UInt32 = 0xB
    static let dytcModePerform: UInt32 = 0x2
    static let dytcModeLowPower: UInt32 = 0x3
    static let dytcModeBalance: UInt32 = 0xF
    // KBLC
    // KBLC(1) returns (type << 1) | 1 — bit 0 is a success flag, not part of the type
    // (DSDT: Return (KBGC | One)). Types match Linux ideapad-laptop.
    static let kblTristate: UInt32 = 0x2
    static let kblTristateAuto: UInt32 = 0x3

    private var kblType: UInt32?

    public init() throws {
        vpc = try VPCConnection()
        if vpc.has(.KBLC), let r = try? vpc.call(.KBLC, 0x1), r & 1 == 1 {
            let t = (r >> 1) & 0xF
            if t == Self.kblTristate || t == Self.kblTristateAuto { kblType = t }
        }
    }

    static func dytcSet(_ function: UInt32, _ mode: UInt32, _ on: Bool) -> UInt32 {
        1 | (function << 12) | (mode << 16) | ((on ? 1 : 0) << 20)
    }

    // MARK: - Read everything

    public func readState() -> ToolboxState {
        var s = ToolboxState()

        if let gbmd = try? vpc.call(.GBMD) {
            s.rawGBMD = gbmd
            s.conservationMode = gbmd & Self.bmConservation != 0
            s.rapidCharge = gbmd & Self.bmRapidCharge != 0
        }

        if let hals = try? vpc.call(.HALS) {
            s.rawHALS = hals
            if hals & Self.halsFnLockSupport != 0 { s.fnLock = hals & Self.halsFnLockOn != 0 }
            if hals & Self.halsUsbSupport != 0 { s.alwaysOnUSB = hals & Self.halsUsbOn != 0 }
            if kblType == nil, hals & Self.halsKbdSupport != 0 {
                s.keyboardBacklightLevels = [.off, .high]
                s.keyboardBacklight = hals & Self.halsKbdOn != 0 ? .high : .off
            }
        }

        if let type = kblType {
            s.keyboardBacklightLevels = type == Self.kblTristateAuto ? [.off, .low, .high, .auto] : [.off, .low, .high]
            if let r = try? vpc.call(.KBLC, (type << 4) | 0x2) {
                s.keyboardBacklight = KeyboardBacklight(rawValue: min((r >> 1) & 0x7FFF, 3))
            }
        }

        if let q = try? vpc.call(.DYTC, Self.dytcQuery), (q >> 8) & 1 == 1 {
            s.dytcVersion = Int((q >> 28) & 0xF)
            if let g = try? vpc.call(.DYTC, Self.dytcGet) {
                s.rawDYTC = g
                switch (g >> 12) & 0xF {
                case Self.dytcModePerform: s.performanceMode = .extremePerformance
                case Self.dytcModeLowPower: s.performanceMode = .batterySaving
                default: s.performanceMode = .intelligentCooling
                }
            }
        }
        return s
    }

    // MARK: - Battery

    public func setConservationMode(_ on: Bool) throws {
        if on, let gbmd = try? vpc.call(.GBMD), gbmd & Self.bmRapidCharge != 0 {
            try vpc.call(.SBMC, 0x08) // rapid charge off first
        }
        try vpc.call(.SBMC, on ? 0x03 : 0x05)
    }

    public func setRapidCharge(_ on: Bool) throws {
        if on, let gbmd = try? vpc.call(.GBMD), gbmd & Self.bmConservation != 0 {
            try vpc.call(.SBMC, 0x05) // conservation off first
        }
        try vpc.call(.SBMC, on ? 0x07 : 0x08)
    }

    // MARK: - Keyboard / USB

    public func setFnLock(_ on: Bool) throws { try vpc.call(.SALS, on ? 0x0E : 0x0F) }

    public func setAlwaysOnUSB(_ on: Bool) throws { try vpc.call(.SALS, on ? 0x0A : 0x0B) }

    public func setKeyboardBacklight(_ level: KeyboardBacklight) throws {
        if let type = kblType {
            if level == .auto && type != Self.kblTristateAuto { throw VPCError.unsupported(L("Auto keyboard backlight")) }
            try vpc.call(.KBLC, (level.rawValue << 16) | (type << 4) | 0x3)
        } else {
            try vpc.call(.SALS, level == .off ? 0x09 : 0x08)
        }
    }

    // MARK: - Performance (Intelligent Cooling)

    public func setPerformanceMode(_ mode: PerformanceMode) throws {
        let q = try vpc.call(.DYTC, Self.dytcQuery)
        guard (q >> 8) & 1 == 1 else { throw VPCError.unsupported(L("DYTC performance control")) }

        if mode == .intelligentCooling {
            try vpc.call(.DYTC, Self.dytcReset)
            return
        }
        let perf = mode == .extremePerformance ? Self.dytcModePerform : Self.dytcModeLowPower
        let current = try vpc.call(.DYTC, Self.dytcGet)
        let inCQL = (current >> 8) & 0xF == Self.dytcFuncCQL

        // Same dance as Linux ideapad-laptop: lift CQL ("lap mode") while switching.
        if inCQL { try vpc.call(.DYTC, Self.dytcSet(Self.dytcFuncCQL, Self.dytcModeBalance, false)) }
        defer {
            if inCQL { _ = try? vpc.call(.DYTC, Self.dytcSet(Self.dytcFuncCQL, Self.dytcModeBalance, true)) }
        }
        try vpc.call(.DYTC, Self.dytcSet(Self.dytcFuncMMC, perf, true))
    }
}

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
    /// True when hardware has no KBLC/I2EC 3-level register and relies on YogaSMC-style VPC bit 1/12
    /// inference (`0 -> 1 -> 2 -> 0` on Fn+Space) paired with SALS 0x08/0x09.
    public var keyboardBacklightInferred3Level: Bool = false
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
    static let halsUsbBatSupport: UInt32 = 1 << 14   // CIBM: USB charging in battery mode supported
    static let halsUsbBatOn: UInt32 = 1 << 15        // CIBF: USB charging in battery mode enabled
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
    private var compalKbd3Level = false
    private var hasVPCREvents = false

    public init() throws {
        vpc = try VPCConnection()
        hasVPCREvents = vpc.hasVPCR()
        if vpc.has(.KBLC), let r = try? vpc.call(.KBLC, 0x1), r & 1 == 1 {
            let t = (r >> 1) & 0xF
            if t == Self.kblTristate || t == Self.kblTristateAuto { kblType = t }
        }
        if kblType == nil, vpc.compalKbdBacklight(op: 0) != nil {
            compalKbd3Level = true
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
            if hals & Self.halsUsbSupport != 0 {
                if hals & Self.halsUsbBatSupport != 0 {
                    // Unified Always-on USB (sleep & shutdown, including on battery): both UCGE and CIBF on.
                    s.alwaysOnUSB = (hals & Self.halsUsbOn != 0) && (hals & Self.halsUsbBatOn != 0)
                } else {
                    s.alwaysOnUSB = hals & Self.halsUsbOn != 0
                }
            }
            if kblType == nil && !compalKbd3Level, hals & Self.halsKbdSupport != 0 {
                if hasVPCREvents {
                    // YogaSMC IdeaVPC pattern: expose Off / Low / High and track Fn+Space via VPC bit 1/12.
                    s.keyboardBacklightLevels = [.off, .low, .high]
                    s.keyboardBacklightInferred3Level = true
                    s.keyboardBacklight = hals & Self.halsKbdOn != 0 ? .low : .off
                } else {
                    s.keyboardBacklightLevels = [.off, .high]
                    s.keyboardBacklight = hals & Self.halsKbdOn != 0 ? .high : .off
                }
            }
        }

        if let type = kblType {
            s.keyboardBacklightLevels = type == Self.kblTristateAuto ? [.off, .low, .high, .auto] : [.off, .low, .high]
            if let r = try? vpc.call(.KBLC, (type << 4) | 0x2) {
                s.keyboardBacklight = KeyboardBacklight(rawValue: min((r >> 1) & 0x7FFF, 3))
            }
        } else if compalKbd3Level {
            s.keyboardBacklightLevels = [.off, .low, .high]
            if let lvl = vpc.compalKbdBacklight(op: 0) {
                s.keyboardBacklight = KeyboardBacklight(rawValue: min(lvl, 2))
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

    public func setAlwaysOnUSB(_ on: Bool) throws {
        let supportsBatMode = ((try? vpc.call(.HALS)) ?? 0) & Self.halsUsbBatSupport != 0
        if supportsBatMode {
            // Verified in CLEC36WW: SALS(0x0A/0x0B) = UCGE on/off, SALS(0x13/0x12) = CIBF on/off!
            if on {
                try vpc.call(.SALS, 0x0A)
                try vpc.call(.SALS, 0x13)
            } else {
                try vpc.call(.SALS, 0x12)
                try vpc.call(.SALS, 0x0B)
            }
        } else {
            try vpc.call(.SALS, on ? 0x0A : 0x0B)
        }
    }

    public func readTouchpadEnabled() -> Bool? {
        vpc.readTouchpadEnabled()
    }

    /// Reads the live hardware AC-adapter bit (`ECF2.RPWR`, byte `0x40` bit 0) directly from the EC,
    /// avoiding the 500 ms `_Q0A` ACPI sleep before `AppleSmartBattery.ExternalConnected` updates.
    public func readACPresent() -> Bool? {
        guard vpc.ecMode() == "compal-pmc2", let ec = try? vpc.readEC(), ec.count > 0x40 else { return nil }
        return (ec[0x40] & 0x01) != 0
    }

    public func readBatteryIdentity() -> ECBatteryIdentity? {
        guard vpc.ecMode() == "compal-pmc2", let ec = try? vpc.readEC() else { return nil }
        return ECBatteryIdentity(compalEC: ec)
    }

    public func setKeyboardBacklight(_ level: KeyboardBacklight) throws {
        if let type = kblType {
            if level == .auto && type != Self.kblTristateAuto { throw VPCError.unsupported(L("Auto keyboard backlight")) }
            try vpc.call(.KBLC, (level.rawValue << 16) | (type << 4) | 0x3)
        } else if compalKbd3Level {
            if level == .auto { throw VPCError.unsupported(L("Auto keyboard backlight")) }
            guard vpc.compalKbdBacklight(op: 1, level: level.rawValue) != nil else {
                throw VPCError.unsupported(L("Keyboard backlight"))
            }
        } else if level == .off {
            try vpc.call(.SALS, 0x09)
        } else if level == .low {
            // On Compal CLEC36WW, SALS(0x08) restores saved duty if non-zero, or sets 50% (Low) if 0.
            // If backlight is currently on (possibly High), reset via SALS(0x09) first to guarantee 50% Low.
            let wasOn = ((try? vpc.call(.HALS)) ?? 0) & Self.halsKbdOn != 0
            if wasOn {
                try vpc.call(.SALS, 0x09)
                usleep(60_000)
            }
            try vpc.call(.SALS, 0x08)
        } else {
            try vpc.call(.SALS, 0x08)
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

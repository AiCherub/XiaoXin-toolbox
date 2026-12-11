import Foundation
import AppKit
import Carbon.HIToolbox

/// All user-configurable shortcut actions in ThinkBook Toolbox.
public enum ShortcutAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case cyclePowerMode
    case toggleMicMute
    case refresh
    case touchpadNotice
    case airplaneMode
    case openSettings
    case lockScreen
    case screenMirroring
    case toggleToolboxPanel

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cyclePowerMode: return L("Cycle power mode")
        case .toggleMicMute: return L("Microphone mute")
        case .refresh: return L("Refresh")
        case .touchpadNotice: return L("Touchpad popup")
        case .airplaneMode: return L("Airplane mode")
        case .openSettings: return L("Open System Settings")
        case .lockScreen: return L("Lock screen")
        case .screenMirroring: return L("Screen mirroring")
        case .toggleToolboxPanel: return L("Open XiaoXin Toolbox")
        }
    }

    public var subtitle: String {
        switch self {
        case .cyclePowerMode: return L("Cycle through Battery Saving, Intelligent Cooling and Extreme Performance")
        case .toggleMicMute: return L("Toggle microphone mute and show popup")
        case .refresh: return L("Simulate Command + R")
        case .touchpadNotice: return L("Show touchpad enabled/disabled popup only")
        case .airplaneMode: return L("Toggle Wi-Fi & Bluetooth and show popup")
        case .openSettings: return L("Open macOS System Settings")
        case .lockScreen: return L("Lock the screen immediately")
        case .screenMirroring: return L("Open Control Center's Screen Mirroring menu")
        case .toggleToolboxPanel: return L("Show or hide the XiaoXin Toolbox panel")
        }
    }

    public var symbol: String {
        switch self {
        case .cyclePowerMode: return "gauge.with.dots.needle.67percent"
        case .toggleMicMute: return "mic.slash.fill"
        case .refresh: return "arrow.clockwise"
        case .touchpadNotice: return "hand.raised.slash.fill"
        case .airplaneMode: return "airplane"
        case .openSettings: return "gearshape.fill"
        case .lockScreen: return "lock.fill"
        case .screenMirroring: return "rectangle.on.rectangle"
        case .toggleToolboxPanel: return "star.fill"
        }
    }
}

/// A recorded trigger: a single key, a modifier+key combo, a media/system-defined key,
/// or a ThinkBookVPC kext hardware event.
public enum ShortcutBinding: Codable, Equatable, Hashable, Sendable {
    /// Carbon virtual key code + Carbon modifier flags (`cmdKey`, `optionKey`, `controlKey`, `shiftKey`; 0 = single key).
    case key(keyCode: UInt16, modifiers: UInt32)
    /// macOS system-defined key (`NSEvent.EventType.systemDefined`, subtype 8, `NX_KEYTYPE_*`).
    case mediaKey(keyType: UInt32)
    /// ThinkBookVPC kext VPC0 WEID event (ThinkBook 16p G4, e.g. 0xF4 for Fn+Q).
    case vpcEvent(code: UInt32)
    /// ThinkBookVPC kext VPC0 VPCR/VPCW bitmask event (IdeaPad / XiaoXin / ThinkBook IML).
    /// `data == nil` matches any data value for that bit (e.g. bit 5 Touchpad on/off).
    case vpcBit(bit: UInt16, data: UInt16?)
    /// ThinkBookVPC kext WMIU/WMIL special key (`_WED`).
    case specialKey(code: UInt32)

    /// Unpacks a `kTBMessageVPCBitEvent` argument `((bit << 16) | data)` into a normalized binding.
    public static func fromVPCBit(packed: UInt32) -> (binding: ShortcutBinding, bit: UInt16, data: UInt16) {
        let bit = UInt16((packed >> 16) & 0xFFFF)
        let data = UInt16(packed & 0xFFFF)
        // Bit 0 (Special Buttons) distinguishes keys by data (0x01/0x40 = Fn+Q, 0x02 = OneKey/Star).
        // Other bits (e.g. bit 5 Touchpad carrying 0/1 state) match by bit regardless of data.
        let binding: ShortcutBinding = (bit == 0)
            ? .vpcBit(bit: bit, data: data)
            : .vpcBit(bit: bit, data: nil)
        return (binding, bit, data)
    }

    /// Returns true if `self` (a stored binding) matches a live `(bit, data)` hardware VPC event.
    public func matchesVPCBit(bit: UInt16, data: UInt16) -> Bool {
        guard case let .vpcBit(b, expectedData) = self, b == bit else { return false }
        guard let expectedData else { return true }
        if expectedData == data { return true }
        // Fn+Q cooling uses 0x01 on some Lenovo models and 0x40 on others.
        if bit == 0 && (expectedData == 0x01 || expectedData == 0x40) && (data == 0x01 || data == 0x40) {
            return true
        }
        return false
    }

    /// Default XiaoXin hardware hotkey bindings (VPC2004 / WMI / top-row keys).
    public static let lenovoVPCDefaults: [ShortcutAction: ShortcutBinding] = [
        .cyclePowerMode: .vpcBit(bit: 0, data: 0x01),
        .toggleMicMute: .vpcBit(bit: 8, data: nil),
        .refresh: .key(keyCode: UInt16(kVK_F5), modifiers: 0),
        .touchpadNotice: .vpcBit(bit: 5, data: nil),
        .airplaneMode: .vpcBit(bit: 13, data: nil),
        .openSettings: .key(keyCode: UInt16(kVK_ANSI_I), modifiers: UInt32(controlKey)),
        .lockScreen: .key(keyCode: UInt16(kVK_ANSI_L), modifiers: UInt32(controlKey)),
        .screenMirroring: .key(keyCode: UInt16(kVK_ANSI_P), modifiers: UInt32(controlKey)),
        .toggleToolboxPanel: .specialKey(code: 0x01),
    ]

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var out: UInt32 = 0
        if flags.contains(.command) { out |= UInt32(cmdKey) }
        if flags.contains(.option) { out |= UInt32(optionKey) }
        if flags.contains(.control) { out |= UInt32(controlKey) }
        if flags.contains(.shift) { out |= UInt32(shiftKey) }
        return out
    }

    public static func modifierSymbols(from flags: NSEvent.ModifierFlags) -> String {
        modifierSymbols(carbon: carbonModifiers(from: flags))
    }

    public static func modifierSymbols(carbon: UInt32) -> String {
        var s = ""
        if carbon & UInt32(controlKey) != 0 { s += "⌃" }
        if carbon & UInt32(optionKey) != 0 { s += "⌥" }
        if carbon & UInt32(shiftKey) != 0 { s += "⇧" }
        if carbon & UInt32(cmdKey) != 0 { s += "⌘" }
        return s
    }

    public var displayString: String {
        switch self {
        case let .key(keyCode, modifiers):
            return Self.modifierSymbols(carbon: modifiers) + Self.keyName(for: keyCode)
        case let .mediaKey(keyType):
            return Self.mediaKeyName(for: keyType)
        case let .vpcEvent(code):
            if code == 0xF4 { return "Fn+Q (VPC 0xF4)" }
            return String(format: "VPC 0x%02X", code)
        case let .vpcBit(bit, data):
            switch (bit, data) {
            case (0, 0x01), (0, 0x40): return "Fn+Q (VPC #0)"
            case (0, 0x02): return "Star/OneKey (VPC #0:02)"
            case (5, _): return L("Touchpad Key") + " (VPC #5)"
            case (6, _): return L("Display Key") + " (VPC #6)"
            case (7, _): return L("Camera Key") + " (VPC #7)"
            case (8, _): return L("Mic Key") + " (VPC #8)"
            case (13, _): return L("Airplane Key") + " (VPC #13)"
            default:
                if let data, data != 0 {
                    return String(format: "VPC #%d:0x%02X", bit, data)
                }
                return "VPC #\(bit)"
            }
        case let .specialKey(code):
            return String(format: "WMI 0x%02X", code)
        }
    }

    public static func keyName(for keyCode: UInt16) -> String {
        if let special = specialKeyNames[keyCode] { return special }
        if let translated = translateKeyCode(keyCode) { return translated }
        return String(format: "Key 0x%02X", keyCode)
    }

    private static let specialKeyNames: [UInt16: String] = [
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
        UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
        UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
        UInt16(kVK_F13): "F13", UInt16(kVK_F14): "F14", UInt16(kVK_F15): "F15", UInt16(kVK_F16): "F16",
        UInt16(kVK_F17): "F17", UInt16(kVK_F18): "F18", UInt16(kVK_F19): "F19", UInt16(kVK_F20): "F20",
        UInt16(kVK_Return): "↩",
        UInt16(kVK_Tab): "⇥",
        UInt16(kVK_Space): "Space",
        UInt16(kVK_Delete): "⌫",
        UInt16(kVK_Escape): "⎋",
        UInt16(kVK_ForwardDelete): "⌦",
        UInt16(kVK_Home): "↖",
        UInt16(kVK_End): "↘",
        UInt16(kVK_PageUp): "⇞",
        UInt16(kVK_PageDown): "⇟",
        UInt16(kVK_LeftArrow): "←",
        UInt16(kVK_RightArrow): "→",
        UInt16(kVK_UpArrow): "↑",
        UInt16(kVK_DownArrow): "↓",
        UInt16(kVK_Help): "Help",
        UInt16(kVK_ANSI_KeypadClear): "⌧",
        UInt16(kVK_ANSI_KeypadEnter): "⌤",
        UInt16(kVK_ANSI_Keypad0): "Num 0", UInt16(kVK_ANSI_Keypad1): "Num 1",
        UInt16(kVK_ANSI_Keypad2): "Num 2", UInt16(kVK_ANSI_Keypad3): "Num 3",
        UInt16(kVK_ANSI_Keypad4): "Num 4", UInt16(kVK_ANSI_Keypad5): "Num 5",
        UInt16(kVK_ANSI_Keypad6): "Num 6", UInt16(kVK_ANSI_Keypad7): "Num 7",
        UInt16(kVK_ANSI_Keypad8): "Num 8", UInt16(kVK_ANSI_Keypad9): "Num 9",
        UInt16(kVK_ANSI_KeypadDecimal): "Num .",
        UInt16(kVK_ANSI_KeypadMultiply): "Num *",
        UInt16(kVK_ANSI_KeypadPlus): "Num +",
        UInt16(kVK_ANSI_KeypadDivide): "Num /",
        UInt16(kVK_ANSI_KeypadMinus): "Num -",
        UInt16(kVK_ANSI_KeypadEquals): "Num =",
        UInt16(kVK_VolumeUp): "Vol+",
        UInt16(kVK_VolumeDown): "Vol-",
        UInt16(kVK_Mute): "Mute",
    ]

    private static let ansiFallback: [UInt16: String] = [
        UInt16(kVK_ANSI_A): "A", UInt16(kVK_ANSI_B): "B", UInt16(kVK_ANSI_C): "C", UInt16(kVK_ANSI_D): "D",
        UInt16(kVK_ANSI_E): "E", UInt16(kVK_ANSI_F): "F", UInt16(kVK_ANSI_G): "G", UInt16(kVK_ANSI_H): "H",
        UInt16(kVK_ANSI_I): "I", UInt16(kVK_ANSI_J): "J", UInt16(kVK_ANSI_K): "K", UInt16(kVK_ANSI_L): "L",
        UInt16(kVK_ANSI_M): "M", UInt16(kVK_ANSI_N): "N", UInt16(kVK_ANSI_O): "O", UInt16(kVK_ANSI_P): "P",
        UInt16(kVK_ANSI_Q): "Q", UInt16(kVK_ANSI_R): "R", UInt16(kVK_ANSI_S): "S", UInt16(kVK_ANSI_T): "T",
        UInt16(kVK_ANSI_U): "U", UInt16(kVK_ANSI_V): "V", UInt16(kVK_ANSI_W): "W", UInt16(kVK_ANSI_X): "X",
        UInt16(kVK_ANSI_Y): "Y", UInt16(kVK_ANSI_Z): "Z",
        UInt16(kVK_ANSI_0): "0", UInt16(kVK_ANSI_1): "1", UInt16(kVK_ANSI_2): "2", UInt16(kVK_ANSI_3): "3",
        UInt16(kVK_ANSI_4): "4", UInt16(kVK_ANSI_5): "5", UInt16(kVK_ANSI_6): "6", UInt16(kVK_ANSI_7): "7",
        UInt16(kVK_ANSI_8): "8", UInt16(kVK_ANSI_9): "9",
        UInt16(kVK_ANSI_Minus): "-", UInt16(kVK_ANSI_Equal): "=",
        UInt16(kVK_ANSI_LeftBracket): "[", UInt16(kVK_ANSI_RightBracket): "]",
        UInt16(kVK_ANSI_Backslash): "\\", UInt16(kVK_ANSI_Semicolon): ";",
        UInt16(kVK_ANSI_Quote): "'", UInt16(kVK_ANSI_Comma): ",",
        UInt16(kVK_ANSI_Period): ".", UInt16(kVK_ANSI_Slash): "/",
        UInt16(kVK_ANSI_Grave): "`",
    ]

    private static func translateKeyCode(_ keyCode: UInt16) -> String? {
        if let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = data.withUnsafeBytes { raw -> OSStatus in
                guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
                return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                                      UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                      &deadKeyState, chars.count, &length, &chars)
            }
            if status == noErr, length > 0 {
                let s = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { return s.uppercased() }
            }
        }
        return ansiFallback[keyCode]
    }

    private static func mediaKeyName(for keyType: UInt32) -> String {
        switch keyType {
        case 0: return "Media Vol+"
        case 1: return "Media Vol-"
        case 2: return "Media Bright+"
        case 3: return "Media Bright-"
        case 7: return "Media Mute"
        case 10: return "Media Mirror"
        case 14: return "Media Eject"
        case 16: return "Media Play"
        case 17: return "Media Next"
        case 18: return "Media Prev"
        case 21: return "Kbd Bright+"
        case 22: return "Kbd Bright-"
        case 23: return "Kbd Light"
        default: return "Media #\(keyType)"
        }
    }

    /// Extracts `(keyType, isKeyDown)` from an `NSEvent` of type `.systemDefined`.
    public static func parseSystemDefined(_ event: NSEvent) -> (keyType: UInt32, isDown: Bool)? {
        guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return nil }
        let data1 = event.data1
        let keyCode = UInt32((data1 & 0xFFFF_0000) >> 16)
        let flags = (data1 & 0x0000_FFFF)
        let keyState = (flags & 0xFF00) >> 8
        let isRepeat = (flags & 0x1) != 0
        guard !isRepeat else { return nil }
        // 0x0A = key down, 0x0B = key up
        if keyState == 0x0A { return (keyCode, true) }
        if keyState == 0x0B { return (keyCode, false) }
        return nil
    }
}

/// Persists custom shortcuts in UserDefaults.
public enum ShortcutStore {
    private static let storageKey = "customShortcuts.v1"

    public static func load(from defaults: UserDefaults = .standard) -> [ShortcutAction: ShortcutBinding] {
        guard let data = defaults.data(forKey: storageKey),
              let raw = try? JSONDecoder().decode([String: ShortcutBinding].self, from: data) else {
            return [:]
        }
        var result: [ShortcutAction: ShortcutBinding] = [:]
        for (k, v) in raw {
            if let action = ShortcutAction(rawValue: k) { result[action] = v }
        }
        return result
    }

    public static func save(_ map: [ShortcutAction: ShortcutBinding], to defaults: UserDefaults = .standard) {
        var raw: [String: ShortcutBinding] = [:]
        for (k, v) in map { raw[k.rawValue] = v }
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

/// Registers and dispatches global hotkeys (Carbon `RegisterEventHotKey` for standard single keys
/// and modifier combos — zero Accessibility permission needed — plus global/local monitors for
/// macOS system-defined media keys).
public final class GlobalHotKeyCenter {
    private static let signature: OSType = 0x5442_5343 // 'TBSC'

    private var handlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: ShortcutAction] = [:]
    private var nextID: UInt32 = 1

    private var mediaGlobalMonitor: Any?
    private var mediaLocalMonitor: Any?
    private var mediaBindings: [UInt32: ShortcutAction] = [:]

    private var currentBindings: [ShortcutAction: ShortcutBinding] = [:]
    public private(set) var failedActions: Set<ShortcutAction> = []

    /// Suspends all active hotkeys while recording a new shortcut.
    public var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            rebuildRegistrations()
        }
    }

    public var onTrigger: ((ShortcutAction) -> Void)?

    public init() {
        installCarbonHandler()
    }

    deinit {
        unregisterAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    public func apply(_ bindings: [ShortcutAction: ShortcutBinding]) {
        currentBindings = bindings
        rebuildRegistrations()
    }

    private func installCarbonHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, user in
            guard let user, let event else { return noErr }
            var hkID = EventHotKeyID()
            let size = MemoryLayout<EventHotKeyID>.size
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil, size, nil, &hkID) == noErr else {
                return noErr
            }
            let center = Unmanaged<GlobalHotKeyCenter>.fromOpaque(user).takeUnretainedValue()
            center.handleCarbonHotKey(hkID.id)
            return noErr
        }, 1, &spec, me, &handlerRef)
    }

    private func handleCarbonHotKey(_ id: UInt32) {
        guard !isSuspended, let action = idToAction[id] else { return }
        onTrigger?(action)
    }

    private func unregisterAll() {
        for ref in hotKeyRefs.values { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        idToAction.removeAll()
        mediaBindings.removeAll()
        if let m = mediaGlobalMonitor { NSEvent.removeMonitor(m); mediaGlobalMonitor = nil }
        if let m = mediaLocalMonitor { NSEvent.removeMonitor(m); mediaLocalMonitor = nil }
    }

    private func rebuildRegistrations() {
        unregisterAll()
        failedActions.removeAll()
        guard !isSuspended else { return }

        for (action, binding) in currentBindings {
            switch binding {
            case let .key(keyCode, modifiers):
                let idNum = nextID
                nextID &+= 1
                if nextID == 0 { nextID = 1 }
                let hkID = EventHotKeyID(signature: Self.signature, id: idNum)
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(UInt32(keyCode), modifiers, hkID,
                                                 GetApplicationEventTarget(), 0, &ref)
                if status == noErr, let ref {
                    hotKeyRefs[idNum] = ref
                    idToAction[idNum] = action
                } else {
                    failedActions.insert(action)
                }
            case let .mediaKey(keyType):
                mediaBindings[keyType] = action
            case .vpcEvent, .vpcBit, .specialKey:
                // Handled via KextEventListener in ToolboxModel.
                break
            }
        }

        if !mediaBindings.isEmpty {
            mediaGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] ev in
                self?.handleMediaEvent(ev)
            }
            mediaLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .systemDefined) { [weak self] ev in
                if self?.handleMediaEvent(ev) == true { return nil }
                return ev
            }
        }
    }

    @discardableResult
    private func handleMediaEvent(_ event: NSEvent) -> Bool {
        guard !isSuspended,
              let parsed = ShortcutBinding.parseSystemDefined(event),
              parsed.isDown,
              let action = mediaBindings[parsed.keyType] else { return false }
        onTrigger?(action)
        return true
    }
}

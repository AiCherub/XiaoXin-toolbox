import Foundation
import CoreAudio
import IOKit
import Carbon.HIToolbox

// Keeps the F1 (speaker mute) and F4 (mic mute) key lights in step with macOS, and makes F4 work.
//
// On the ThinkBook 16p Gen 4 both keys arrive as PS/2 scancodes (checked with VoodooPS2's
// LogScanCodes): F1 = e020, the standard mute key macOS already handles; F4 = e057, which
// VoodooPS2 passes on as a non-existent key. acpi/SSDT-PS2K-MicMute.aml remaps e057 to F20, and
// this file catches F20 as a global hotkey (no Accessibility permission needed).
// The keyboard controller flips each light by itself on every press without knowing macOS's
// state, so the lights are set from macOS's real mute state through WMIU.WMSK
// (1/2 mic on/off, 4/5 speaker on/off) and set again just after any key press.

// MARK: - CoreAudio helpers

public enum AudioMute {
    static func defaultDevice(input: Bool) -> AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    static func address(_ sel: AudioObjectPropertySelector, input: Bool, element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
                                   mElement: element)
    }

    /// The first element (main, then channel 1) that has the property.
    static func element(_ dev: AudioObjectID, _ sel: AudioObjectPropertySelector, input: Bool) -> UInt32? {
        for el in [kAudioObjectPropertyElementMain, 1] {
            var a = address(sel, input: input, element: el)
            if AudioObjectHasProperty(dev, &a) { return el }
        }
        return nil
    }

    static func getMute(_ dev: AudioObjectID, input: Bool) -> Bool? {
        guard let el = element(dev, kAudioDevicePropertyMute, input: input) else { return nil }
        var a = address(kAudioDevicePropertyMute, input: input, element: el)
        var v: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v != 0 : nil
    }

    static func setMute(_ dev: AudioObjectID, input: Bool, _ on: Bool) -> Bool {
        guard let el = element(dev, kAudioDevicePropertyMute, input: input) else { return false }
        var a = address(kAudioDevicePropertyMute, input: input, element: el)
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(dev, &a, &settable) == noErr, settable.boolValue else { return false }
        var v: UInt32 = on ? 1 : 0
        return AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    static func getVolume(_ dev: AudioObjectID, input: Bool) -> Float32? {
        guard let el = element(dev, kAudioDevicePropertyVolumeScalar, input: input) else { return nil }
        var a = address(kAudioDevicePropertyVolumeScalar, input: input, element: el)
        var v: Float32 = 0; var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    /// Muted = the device's mute flag, or (if it has none) volume at zero.
    public static func isMuted(input: Bool) -> Bool? {
        guard let dev = defaultDevice(input: input) else { return nil }
        if let m = getMute(dev, input: input) { return m || (getVolume(dev, input: input) ?? 1) == 0 }
        return getVolume(dev, input: input).map { $0 == 0 }
    }

    /// Toggles mute on the default device. Falls back to volume 0 / restore for devices without a mute control.
    static var savedVolume: [Bool: Float32] = [:]
    public static func toggle(input: Bool) {
        guard let dev = defaultDevice(input: input) else { return }
        let muted = isMuted(input: input) ?? false
        if setMute(dev, input: input, !muted) {
            // Unmuting a device whose volume is 0 would stay silent: bring it back to a sane level.
            if muted, (getVolume(dev, input: input) ?? 1) == 0 { setVolume(dev, input: input, savedVolume[input] ?? 0.5) }
            return
        }
        if muted { setVolume(dev, input: input, savedVolume[input] ?? 0.5) }
        else { savedVolume[input] = getVolume(dev, input: input); setVolume(dev, input: input, 0) }
    }

    static func setVolume(_ dev: AudioObjectID, input: Bool, _ v: Float32) {
        guard let el = element(dev, kAudioDevicePropertyVolumeScalar, input: input) else { return }
        var a = address(kAudioDevicePropertyVolumeScalar, input: input, element: el)
        var value = v
        AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }
}

// MARK: - F20 hotkey (the remapped mic-mute key)

public final class MicMuteHotKey {
    private var ref: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    public init?(action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(GetApplicationEventTarget(), { _, _, user in
            guard let user else { return noErr }
            Unmanaged<MicMuteHotKey>.fromOpaque(user).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, me, &handlerRef) == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x5442_4D4D) /* 'TBMM' */, id: 1)
        guard RegisterEventHotKey(UInt32(kVK_F20), 0, id, GetApplicationEventTarget(), 0, &ref) == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            return nil
        }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}

// MARK: - Events from the kext

/// Listens for one kind of event the ThinkBookVPC kext forwards to user space.
public final class KextEventListener {
    public enum Kind {
        /// WMIU/WMIL special keys, _WED codes (LSK20 and LSK).
        case specialKey
        /// VPC0 WEID notifications (kext 1.3.0+, ThinkBook 16p G4); code is EC0.WEID (e.g. 0xF4 for Fn+Q).
        case vpc
        /// GameZone WMI notifications (kext 1.3.0+), recorded only.
        case gameZone
        /// IdeaPad/ThinkBook VPC2004 VPCR/VPCW bitmask events: (bit << 16) | data.
        case vpcBit

        var serviceClass: String { (self == .vpc || self == .vpcBit) ? "local_thinkbook_VPC" : "local_thinkbook_WMIU" }
        /// The property that tells the service / kext version apart.
        var counterProperty: String {
            switch self {
            case .specialKey: return "SpecialKeyEvents"
            case .vpc: return "VPCEvents"
            case .gameZone: return "GameZoneEvents"
            case .vpcBit: return "VPCBitEvents"
            }
        }
        /// iokit_vendor_specific_msg(0x54/0x55/0x56/0x57), see ThinkBookVPC.hpp.
        var message: UInt32 {
            switch self {
            case .specialKey: return 0xE3FF_8054
            case .vpc: return 0xE3FF_8055
            case .gameZone: return 0xE3FF_8056
            case .vpcBit: return 0xE3FF_8057
            }
        }
    }

    private let kind: Kind
    private var port: IONotificationPortRef?
    private var notification: io_object_t = 0
    private let handler: (UInt32) -> Void

    /// Calls `handler` on the main queue with each event code. Returns nil if the driver (or the
    /// kext version that sends this kind of event) isn't loaded.
    public init?(_ kind: Kind, handler: @escaping (UInt32) -> Void) {
        self.kind = kind
        self.handler = handler
        guard let service = Self.findService(kind) else { return nil }
        defer { IOObjectRelease(service) }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let kr = IOServiceAddInterestNotification(port, service, kIOGeneralInterest, { refcon, _, type, arg in
            guard let refcon else { return }
            let me = Unmanaged<KextEventListener>.fromOpaque(refcon).takeUnretainedValue()
            guard type == me.kind.message else { return }
            me.handler(UInt32(truncatingIfNeeded: Int(bitPattern: arg)))
        }, refcon, &notification)
        guard kr == KERN_SUCCESS else { IONotificationPortDestroy(port); self.port = nil; return nil }
    }

    private static func findService(_ kind: Kind) -> io_service_t? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kind.serviceClass), &it) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(it) }
        while true {
            let s = IOIteratorNext(it)
            if s == 0 { return nil }
            if let v = IORegistryEntryCreateCFProperty(s, kind.counterProperty as CFString, kCFAllocatorDefault, 0) {
                _ = v.takeRetainedValue()
                return s
            }
            IOObjectRelease(s)
        }
    }

    deinit {
        if notification != 0 { IOObjectRelease(notification) }
        if let port { IONotificationPortDestroy(port) }
    }
}

// MARK: - Sync

public final class MuteSync {
    private let vpc: VPCConnection
    private var keys: KextEventListener?
    private var micKey: MicMuteHotKey?
    private var timer: Timer?
    private var ticks = 0
    private var lastSpeaker: Bool?
    private var lastMic: Bool?
    public private(set) var lastKey: UInt32?
    public var onKey: ((UInt32) -> Void)?
    /// Called after the F4 key toggles the microphone, with the new mute state.
    public var onMicToggle: ((Bool) -> Void)?

    public var available: Bool { vpc.has(.WMSK) }
    public var keysAvailable: Bool { keys != nil }

    public init(vpc: VPCConnection) {
        self.vpc = vpc
    }

    public func start() {
        guard available else { return }
        keys = KextEventListener(.specialKey) { [weak self] code in self?.handleKey(code) }
        micKey = MicMuteHotKey { [weak self] in
            AudioMute.toggle(input: true)
            self?.reassert()
            if let m = AudioMute.isMuted(input: true) { self?.onMicToggle?(m) }
        }
        reassert()
        // Polling is cheap and also catches the F1 key, default-device switches, volume-to-zero,
        // other apps muting, etc. Every 2 s the lights are re-sent even without a change, which
        // undoes the keyboard controller flipping a light on its own.
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.ticks += 1
            if self.ticks % 8 == 0 { self.lastSpeaker = nil; self.lastMic = nil }
            self.sync()
        }
    }

    public var micKeyAvailable: Bool { micKey != nil }

    public func stop() {
        timer?.invalidate(); timer = nil; keys = nil; micKey = nil
    }

    /// Re-send both lights now and again shortly after, since the controller flips its light
    /// on key release as well as on press.
    func reassert() {
        lastSpeaker = nil; lastMic = nil; sync()
        for delay in [0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.lastSpeaker = nil; self?.lastMic = nil; self?.sync()
            }
        }
    }

    /// A WMIU special key. F1/F4 don't send these on the 16p Gen 4 (they are PS/2 keys, see
    /// above), and no code has been confirmed for any key, so nothing is toggled here; the
    /// lights are only re-sent in case the controller flipped one.
    func handleKey(_ code: UInt32) {
        lastKey = code
        onKey?(code)
        reassert()
    }

    public func sync() {
        if let m = AudioMute.isMuted(input: false), m != lastSpeaker {
            if (try? vpc.call(.WMSK, m ? 0x04 : 0x05)) != nil { lastSpeaker = m }
        }
        if let m = AudioMute.isMuted(input: true), m != lastMic {
            if (try? vpc.call(.WMSK, m ? 0x01 : 0x02)) != nil { lastMic = m }
        }
    }
}

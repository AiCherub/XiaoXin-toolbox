import Foundation
import CoreAudio
import IOKit

// CoreAudio microphone/speaker mute helpers and kext hardware-event listeners.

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

import Foundation
import CoreAudio
import AudioToolbox
import IOKit

// CoreAudio microphone/speaker mute helpers and kext hardware-event listeners.

// MARK: - CoreAudio helpers

public enum AudioMute {
    private static let savedVolumesKey = "audioMute.savedVolumes.v1"
    private static let legacyRerouteStateKey = "audioMute.rerouteState.v1"
    private static let internalMicDataSource: UInt32 = 0x696D_6963 // 'imic'

    private struct LegacyRerouteState: Codable {
        var originalUID: String
        var sinkUID: String
        var sinkWasMuted: Bool?
        var sinkPrevVolume: Float32?
    }

    /// Cleans up any leftover reroute state from an earlier version so default input and Line Input
    /// are cleanly restored on upgrade.
    public static func startMonitoring() {
        cleanupLegacyRerouteStateIfNeeded()
    }

    /// Releases any CoreAudio HogMode exclusive lock held by this process and restores input
    /// controls cleanly when the app exits.
    public static func cleanupOnTerminate() {
        for dev in allDevices() where hasStreams(dev, input: true) && isHoggedBySelf(dev) {
            setMute(dev, input: true, false)
            if let uid = deviceUID(dev), (getVolume(dev, input: true) ?? 0) <= 0.01 {
                setVolume(dev, input: true, savedVolume(for: uid) ?? 0.5)
            }
            _ = setHogMode(dev, acquire: false)
        }
    }

    private static func cleanupLegacyRerouteStateIfNeeded() {
        guard let data = UserDefaults.standard.data(forKey: legacyRerouteStateKey) else { return }
        UserDefaults.standard.removeObject(forKey: legacyRerouteStateKey)
        guard let state = try? JSONDecoder().decode(LegacyRerouteState.self, from: data) else { return }
        if let cur = defaultDevice(input: true), deviceUID(cur) == state.sinkUID,
           let orig = deviceByUID(state.originalUID) {
            setMute(orig, input: true, false)
            if (getVolume(orig, input: true) ?? 0) <= 0.01 {
                setVolume(orig, input: true, savedVolume(for: state.originalUID) ?? 0.5)
            }
            _ = setDefaultDevice(orig, input: true)
        }
        if let sink = deviceByUID(state.sinkUID) {
            if let prevVol = state.sinkPrevVolume, prevVol > 0.01 {
                setVolume(sink, input: true, prevVol)
            }
            if state.sinkWasMuted != true {
                setMute(sink, input: true, false)
            }
        }
    }

    // MARK: - Device queries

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

    @discardableResult
    static func setDefaultDevice(_ dev: AudioObjectID, input: Bool) -> Bool {
        var id = dev
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id
        ) == noErr
    }

    static func allDevices() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devices) == noErr else {
            return []
        }
        return devices
    }

    static func deviceUID(_ dev: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var raw: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let st = withUnsafeMutablePointer(to: &raw) { ptr in
            AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, ptr)
        }
        guard st == noErr, let raw else { return nil }
        return raw.takeRetainedValue() as String
    }

    static func deviceByUID(_ uid: String) -> AudioObjectID? {
        allDevices().first { deviceUID($0) == uid }
    }

    static func hasStreams(_ dev: AudioObjectID, input: Bool) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, input: input, element: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr && size > 0
    }

    static func isAlive(_ dev: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &alive) == noErr else { return true }
        return alive != 0
    }

    static func isHidden(_ dev: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        var hidden: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &hidden) == noErr else { return false }
        return hidden != 0
    }

    static func transportType(_ dev: AudioObjectID) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &val) == noErr ? val : nil
    }

    static func dataSource(_ dev: AudioObjectID, input: Bool) -> UInt32? {
        var addr = address(kAudioDevicePropertyDataSource, input: input, element: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &val) == noErr ? val : nil
    }

    static func address(_ sel: AudioObjectPropertySelector, input: Bool, element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
                                   mElement: element)
    }

    static func channelCount(_ dev: AudioObjectID, input: Bool) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, input: input, element: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr, size > 0 else { return 2 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, raw) == noErr else { return 2 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        let total = abl.reduce(0) { $0 + Int($1.mNumberChannels) }
        return max(total, 1)
    }

    /// All elements (main element 0 plus channels 1...N) that expose `sel`.
    static func elements(_ dev: AudioObjectID, _ sel: AudioObjectPropertySelector, input: Bool) -> [UInt32] {
        let maxCh = UInt32(max(channelCount(dev, input: input), 2))
        var result: [UInt32] = []
        for el in 0...maxCh {
            var a = address(sel, input: input, element: el)
            if AudioObjectHasProperty(dev, &a) { result.append(el) }
        }
        return result
    }

    // MARK: - Mute & Volume controls (all channels + VirtualMainVolume)

    static func getMute(_ dev: AudioObjectID, input: Bool) -> Bool? {
        let els = elements(dev, kAudioDevicePropertyMute, input: input)
        guard !els.isEmpty else { return nil }

        func read(_ el: UInt32) -> Bool? {
            var a = address(kAudioDevicePropertyMute, input: input, element: el)
            var v: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? (v != 0) : nil
        }

        if els.contains(kAudioObjectPropertyElementMain), let main = read(kAudioObjectPropertyElementMain), main {
            return true
        }
        let channels = els.filter { $0 != kAudioObjectPropertyElementMain }
        if !channels.isEmpty {
            let values = channels.compactMap(read)
            if !values.isEmpty { return values.allSatisfy { $0 } }
        }
        if els.contains(kAudioObjectPropertyElementMain) {
            return read(kAudioObjectPropertyElementMain)
        }
        return nil
    }

    @discardableResult
    static func setMute(_ dev: AudioObjectID, input: Bool, _ on: Bool) -> Bool {
        let els = elements(dev, kAudioDevicePropertyMute, input: input)
        guard !els.isEmpty else { return false }
        var succeeded = false
        for el in els {
            var a = address(kAudioDevicePropertyMute, input: input, element: el)
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(dev, &a, &settable) == noErr, settable.boolValue else { continue }
            var v: UInt32 = on ? 1 : 0
            if AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr {
                succeeded = true
            }
        }
        return succeeded
    }

    static func getVolume(_ dev: AudioObjectID, input: Bool) -> Float32? {
        var virtualAddr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                  input: input, element: kAudioObjectPropertyElementMain)
        if AudioObjectHasProperty(dev, &virtualAddr) {
            var v: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(dev, &virtualAddr, 0, nil, &size, &v) == noErr {
                return v
            }
        }
        let els = elements(dev, kAudioDevicePropertyVolumeScalar, input: input)
        guard !els.isEmpty else { return nil }
        let values: [Float32] = els.compactMap { el in
            var a = address(kAudioDevicePropertyVolumeScalar, input: input, element: el)
            var v: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr ? v : nil
        }
        return values.max()
    }

    @discardableResult
    static func setVolume(_ dev: AudioObjectID, input: Bool, _ v: Float32) -> Bool {
        let clamped = max(0, min(1, v))
        var succeeded = false

        var virtualAddr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                  input: input, element: kAudioObjectPropertyElementMain)
        if AudioObjectHasProperty(dev, &virtualAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(dev, &virtualAddr, &settable) == noErr, settable.boolValue {
                var val = clamped
                if AudioObjectSetPropertyData(dev, &virtualAddr, 0, nil, UInt32(MemoryLayout<Float32>.size), &val) == noErr {
                    succeeded = true
                }
            }
        }

        // Also ensure every individual channel element matches (critical on stereo devices where
        // element 0 has no VolumeScalar, or when VirtualMainVolume is absent/partial).
        for el in elements(dev, kAudioDevicePropertyVolumeScalar, input: input) {
            var a = address(kAudioDevicePropertyVolumeScalar, input: input, element: el)
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(dev, &a, &settable) == noErr, settable.boolValue else { continue }
            var current: Float32 = -1
            var sz = UInt32(MemoryLayout<Float32>.size)
            if succeeded, AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &current) == noErr,
               abs(current - clamped) < 0.005 {
                continue
            }
            var val = clamped
            if AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &val) == noErr {
                succeeded = true
            }
        }
        return succeeded
    }

    // MARK: - TGLDmic detection & silent sink selection

    /// True when TGLDmic.kext is loaded and injecting Intel cAVS DMIC audio via its AppleHDA
    /// `convertInputSamples` Lilu hook (which bypasses AppleHDA's hardware mute & gain controls).
    private static func tgldmicInfo() -> (active: Bool, targetUID: String?) {
        guard let props = registryProperties(of: "TGLDmic") else { return (false, nil) }
        let liluHook = (props["LiluHook"] as? NSNumber)?.boolValue ?? false
        let hookRouteOk = ((props["HookRouteOk"] as? NSNumber)?.intValue ?? 0) != 0
        let injectState = ((props["InjectState"] as? NSNumber)?.intValue ?? 0) != 0
        guard liluHook || hookRouteOk || injectState else { return (false, nil) }

        var targetUID: String?
        if let log = props["Log"] as? [String] {
            for line in log.reversed() {
                if let range = line.range(of: "internal-mic engine ") {
                    let rest = line[range.upperBound...]
                    let uid = rest.split(separator: " ", maxSplits: 1).first.map(String.init)
                    if let uid, !uid.isEmpty {
                        targetUID = uid
                        break
                    }
                }
            }
        }
        return (true, targetUID)
    }

    static func isTGLDmicInjected(_ dev: AudioObjectID) -> Bool {
        let info = tgldmicInfo()
        guard info.active else { return false }
        if let targetUID = info.targetUID, let uid = deviceUID(dev) {
            return uid == targetUID
        }
        guard transportType(dev) == kAudioDeviceTransportTypeBuiltIn else { return false }
        if dataSource(dev, input: true) == internalMicDataSource { return true }
        return false
    }

    // MARK: - HogMode exclusive lock (for drivers that ignore Mute & Volume, e.g. TGLDmic)

    static func getHogMode(_ dev: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var pid: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &pid) == noErr ? pid : nil
    }

    static func canUseHogMode(_ dev: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(dev, &addr, &settable) == noErr && settable.boolValue
    }

    static func isHoggedBySelf(_ dev: AudioObjectID) -> Bool {
        getHogMode(dev) == getpid()
    }

    /// Returns an input device currently hogged by this process, if any.
    /// Needed because `coreaudiod` temporarily moves `DefaultInputDevice` away while the default
    /// input is hogged (and automatically moves it back when HogMode is released).
    static func hoggedInputDevice() -> AudioObjectID? {
        allDevices().first { hasStreams($0, input: true) && isHoggedBySelf($0) }
    }

    /// Idempotently acquires or releases CoreAudio HogMode on `dev`.
    /// Note: CoreAudio's `AudioObjectSetPropertyData` for `kAudioDevicePropertyHogMode` toggles
    /// ownership regardless of the input value, so we always inspect current ownership first.
    @discardableResult
    static func setHogMode(_ dev: AudioObjectID, acquire: Bool) -> Bool {
        guard canUseHogMode(dev), let current = getHogMode(dev) else { return false }
        let me = getpid()
        if acquire {
            if current == me { return true }
            guard current == -1 else { return false } // owned by another process
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyHogMode,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = me
            let st = AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<pid_t>.size), &pid)
            return st == noErr && (pid == me || getHogMode(dev) == me)
        } else {
            if current != me { return true }
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyHogMode,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = -1
            let st = AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<pid_t>.size), &pid)
            return st == noErr && (pid == -1 || getHogMode(dev) == -1)
        }
    }

    // MARK: - Persistence helpers

    private static func savedVolume(for uid: String) -> Float32? {
        let dict = UserDefaults.standard.dictionary(forKey: savedVolumesKey) as? [String: Double]
        guard let v = dict?[uid], v > 0.01 else { return nil }
        return Float32(v)
    }

    private static func saveVolume(_ v: Float32, for uid: String) {
        guard v > 0.01 else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: savedVolumesKey) as? [String: Double]) ?? [:]
        dict[uid] = Double(v)
        UserDefaults.standard.set(dict, forKey: savedVolumesKey)
    }

    // MARK: - Public API

    /// Muted = active HogMode lock held by this process (for TGLDmic / uncontrollable inputs),
    /// or the device's mute flag, or (if it has none / volume was zeroed) volume at zero.
    public static func isMuted(input: Bool) -> Bool? {
        if input, hoggedInputDevice() != nil {
            return true
        }
        guard let dev = defaultDevice(input: input) else { return nil }
        if input {
            // A TGLDmic-hooked AppleHDAEngineInput ignores both hardware mute and gain;
            // if HogMode is available and not currently held by us, audio is still live.
            if isTGLDmicInjected(dev), canUseHogMode(dev) {
                return false
            }
        }
        if let m = getMute(dev, input: input) {
            return m || (getVolume(dev, input: input) ?? 1) <= 0.001
        }
        return getVolume(dev, input: input).map { $0 <= 0.001 }
    }

    /// Toggles mute on the default audio device.
    /// For input devices:
    /// - Sets BOTH all-channel `Mute` AND `VirtualMainVolume` / all-channel `VolumeScalar = 0`
    ///   (saving and restoring the prior volume per device UID), so System Settings stays in sync
    ///   and drivers that ignore `kAudioDevicePropertyMute` are still silenced.
    /// - When the default input is hooked by `TGLDmic` (which bypasses AppleHDA mute and gain in
    ///   `convertInputSamples`) or exposes neither mute nor volume controls, acquires CoreAudio
    ///   `kAudioDevicePropertyHogMode` on the device itself so already-running apps pinned to that
    ///   device are blocked from capturing audio; `coreaudiod` automatically restores default input
    ///   when HogMode is released.
    @discardableResult
    public static func toggle(input: Bool) -> Bool? {
        if input {
            cleanupLegacyRerouteStateIfNeeded()
            // 1. If we currently hold HogMode on an input device, release it and restore controls.
            //    Check this before `defaultDevice(input: true)` because `coreaudiod` temporarily
            //    reassigns the default input device while the original one is hogged.
            if let hogged = hoggedInputDevice() {
                let uid = deviceUID(hogged)
                setMute(hogged, input: true, false)
                if (getVolume(hogged, input: true) ?? 0) <= 0.01 {
                    setVolume(hogged, input: true, uid.flatMap(savedVolume(for:)) ?? 0.5)
                }
                _ = setHogMode(hogged, acquire: false)
                return false
            }
        }
        guard let dev = defaultDevice(input: input) else { return nil }

        if input {
            let currentlyMuted = isMuted(input: true) ?? false
            let uid = deviceUID(dev)

            if currentlyMuted {
                setMute(dev, input: true, false)
                if (getVolume(dev, input: true) ?? 0) <= 0.01 {
                    let restoreVol = uid.flatMap(savedVolume(for:)) ?? 0.5
                    setVolume(dev, input: true, restoreVol)
                }
                return isMuted(input: true) ?? false
            }

            // Muting: save current non-zero volume first.
            if let uid, let curVol = getVolume(dev, input: true), curVol > 0.01 {
                saveVolume(curVol, for: uid)
            }

            let mutedOK = setMute(dev, input: true, true)
            let volOK = setVolume(dev, input: true, 0)

            if isTGLDmicInjected(dev) || (!mutedOK && !volOK) {
                if setHogMode(dev, acquire: true) {
                    return true
                }
            }
            return isMuted(input: true)
        }

        // Output (speaker) toggle:
        let muted = isMuted(input: false) ?? false
        let uid = deviceUID(dev)
        if setMute(dev, input: false, !muted) {
            if muted, (getVolume(dev, input: false) ?? 1) <= 0.001 {
                setVolume(dev, input: false, uid.flatMap(savedVolume(for:)) ?? 0.5)
            }
            return isMuted(input: false)
        }
        if muted {
            setVolume(dev, input: false, uid.flatMap(savedVolume(for:)) ?? 0.5)
        } else {
            if let uid, let v = getVolume(dev, input: false), v > 0.01 { saveVolume(v, for: uid) }
            setVolume(dev, input: false, 0)
        }
        return isMuted(input: false)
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

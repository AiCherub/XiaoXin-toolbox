import Foundation
import CoreAudio
import CSpeakerDSP

/// UI text from the app bundle's Localizable.strings (same lookup as ThinkBookKit's L()).
func L(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: key, table: nil) }
func L(_ key: String, _ args: CVarArg...) -> String { String(format: L(key), locale: Locale.current, arguments: args) }

// Speaker tuning: a macOS stand-in for the Windows Dolby processing on this laptop's speakers.
//
//   all apps ──► (system output) ── muted while tapped
//        └──► Core Audio process tap ──► speaker DSP ──► built-in speakers
//
// A global process tap (macOS 14.2+) captures what every other app plays and mutes the
// original. A private aggregate device pairs that tap with the real output device, and an
// IOProc runs the DSP from docs/vantage-more-features.md on the way through.
// Nothing is installed: when this app quits, macOS removes the tap and normal audio returns.
// It only runs on the built-in output while it is not on headphones; the tuning is for the speakers.

public enum SpeakerProfile: String, CaseIterable, Identifiable, Sendable {
    case dynamic, movie, music, game, voice
    public var id: String { rawValue }
    public var title: String { L(rawValue.capitalized) }
    public var symbol: String {
        switch self {
        case .dynamic: return "waveform"
        case .movie: return "film"
        case .music: return "music.note"
        case .game: return "gamecontroller"
        case .voice: return "person.wave.2"
        }
    }
}

public enum SpeakerEQStatus: Equatable, Sendable {
    case off
    case running(device: String, sampleRate: Double)
    case waiting(String)           // enabled, but not on the speakers right now
    case failed(String)
    case unsupported               // macOS older than 14.2
    case needsPermission           // System Audio Recording is off (or was granted to an older build)

    public var text: String {
        switch self {
        case .off: return L("Off")
        case .running(let d, let sr): return L("On: %@, %ld kHz", d, Int(sr / 1000))
        case .waiting(let why): return L("Paused: %@", L(why))
        case .failed(let why): return why
        case .unsupported: return L("Needs macOS 14.2 or newer")
        case .needsPermission: return L("System Audio Recording is not allowed for this version of the app. Click Ask again, then Allow. (If the switch in System Settings already looks on, it belongs to an older version.)")
        }
    }
}

@MainActor
public final class SpeakerEQ {
    public private(set) var status: SpeakerEQStatus = .off { didSet { if status != oldValue { onStatus?(status) } } }
    public var onStatus: ((SpeakerEQStatus) -> Void)?
    public private(set) var enabled = false
    public var profile: SpeakerProfile = .dynamic { didSet { pushParams() } }

    private var session: AnyObject?          // TapSession on macOS 14.2+
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var watchedDevice: AudioObjectID = 0

    /// True while sound goes to the built-in speakers (not headphones, Bluetooth, HDMI, USB…).
    /// Kept up to date even while tuning is off, so the UI can grey out the switch.
    public private(set) var outputIsBuiltInSpeakers = true {
        didSet { if outputIsBuiltInSpeakers != oldValue { onOutputChange?(outputIsBuiltInSpeakers) } }
    }
    public var onOutputChange: ((Bool) -> Void)?

    public init() {
        // Always watch the default output (cheap), whether or not tuning is on.
        installSystemListener()
        updateOutput()
    }

    public func setEnabled(_ on: Bool) {
        enabled = on
        reconcile()
    }

    @discardableResult
    private func updateOutput() -> AudioObjectID? {
        let dev = CA.defaultOutputDevice()
        if let dev { watchDevice(dev) }
        outputIsBuiltInSpeakers = dev.map { Self.unsuitable($0) == nil } ?? false
        return dev
    }

    /// Re-checks the output device and starts, stops or rebuilds the tap to match.
    public func reconcile() {
        let current = updateOutput()
        guard enabled else { teardown(); status = .off; return }
        guard #available(macOS 14.2, *) else { status = .unsupported; return }

        guard let dev = current else { teardown(); status = .waiting("no output device"); return }
        if let why = Self.unsuitable(dev) { teardown(); status = .waiting(why); return }

        // The tap mutes every app and, without System Audio Recording permission, hands back
        // silence. So never build it until the permission is granted.
        switch AudioCapturePermission.status {
        case .authorized: break
        case .denied:
            teardown()
            status = .needsPermission
            return
        case .unknown:
            teardown()
            status = .waiting("asking for System Audio Recording permission")
            AudioCapturePermission.request { [weak self] _ in self?.reconcile() }
            return
        }

        let rate = CA.nominalRate(dev)
        if let s = session as? TapSession, s.outputDevice == dev, s.sampleRate == rate { return }
        teardown()
        do {
            let s = try TapSession(output: dev)
            session = s
            pushParams()
            try s.start()
            status = .running(device: CA.name(dev) ?? "Speakers", sampleRate: s.sampleRate)
        } catch {
            teardown()
            status = .failed(L("Could not start: %@", "\(error)"))
        }
    }

    /// Clears the stored System Audio Recording decision and asks again. Needed when the
    /// permission was given to an older build: System Settings then shows it as on, but macOS
    /// reports "denied" to this build and never shows the prompt by itself.
    public func askPermissionAgain() {
        AudioCapturePermission.reset()
        reconcile()
    }

    /// Why this device should not get the speaker tuning, or nil if it should.
    static func unsuitable(_ dev: AudioObjectID) -> String? {
        if CA.transport(dev) != kAudioDeviceTransportTypeBuiltIn { return "output is not the built-in speakers" }
        if CA.dataSource(dev) == 0x6864_706E /* 'hdpn' */ { return "headphones are plugged in" }
        return nil
    }

    private func pushParams() {
        guard #available(macOS 14.2, *), let s = session as? TapSession else { return }
        s.setParams(Self.params(for: profile))
    }

    static func params(for profile: SpeakerProfile) -> tb_dsp_params {
        let t = DolbyTuning.profiles[profile]!
        var p = tb_dsp_params()
        p.bypass = 0
        withUnsafeMutableBytes(of: &p.band_hz) { raw in
            let b = raw.bindMemory(to: Float.self)
            for i in 0..<Int(TB_DSP_BANDS) { b[i] = DolbyTuning.bandHz[i] }
        }
        withUnsafeMutableBytes(of: &p.eq_db) { raw in
            let b = raw.bindMemory(to: Float.self)
            for i in 0..<Int(TB_DSP_BANDS) { b[i] = t.eqLeft[i]; b[Int(TB_DSP_BANDS) + i] = t.eqRight[i] }
        }
        p.boost_db = t.boostDB
        p.bass_limit_db = t.bassLimitDB
        p.bass_xover_hz = 850
        p.leveler_amount = t.leveler
        p.dialog_amount = t.dialog
        p.limiter_ceiling_db = -1
        return p
    }

    private func teardown() {
        if #available(macOS 14.2, *), let s = session as? TapSession { s.stop() }
        session = nil
    }

    // MARK: Listeners (default output, headphone jack, sample rate)

    private func installSystemListener() {
        guard listeners.isEmpty else { return }
        addListener(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
    }

    private func watchDevice(_ dev: AudioObjectID) {
        guard dev != watchedDevice else { return }
        listeners.removeAll { entry in
            guard entry.0 == watchedDevice else { return false }
            var a = entry.1
            AudioObjectRemovePropertyListenerBlock(entry.0, &a, DispatchQueue.main, entry.2)
            return true
        }
        watchedDevice = dev
        addListener(dev, kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput)
        addListener(dev, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal)
        addListener(dev, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal)
    }

    private func addListener(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(obj, &a) else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Let the device settle (jack detection, rate switch) before rebuilding.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                Task { @MainActor in self?.reconcile() }
            }
        }
        if AudioObjectAddPropertyListenerBlock(obj, &a, DispatchQueue.main, block) == noErr {
            listeners.append((obj, a, block))
        }
    }

    private func removeListeners() {
        for (obj, addr, block) in listeners {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(obj, &a, DispatchQueue.main, block)
        }
        listeners.removeAll()
        watchedDevice = 0
    }
}

// MARK: - The tap + aggregate device + IOProc

@available(macOS 14.2, *)
final class TapSession {
    let outputDevice: AudioObjectID
    private(set) var sampleRate: Double = 48000
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let dsp: OpaquePointer

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ step: String, _ status: OSStatus) { description = "\(step) (\(CA.fourCC(status)))" }
        init(_ text: String) { description = text }
    }

    init(output: AudioObjectID) throws {
        outputDevice = output
        guard let outUID = CA.uid(output) else { throw Failure("output device has no UID") }

        // 1. Tap every process except this one, muting their direct output while tapped.
        let me = CA.processObject(pid: getpid())
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: me.map { [$0] } ?? [])
        desc.name = "ThinkBook Speaker Tuning"
        desc.isPrivate = true
        desc.muteBehavior = CATapMuteBehavior.mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { throw Failure("creating the audio tap failed", err) }
        tapID = tap

        // 2. Private aggregate: the real speakers as output, the tap as input.
        let agg: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ThinkBook Speaker Tuning",
            kAudioAggregateDeviceUIDKey: "local.thinkbook.speakertuning.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var aggID = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID)
        guard err == noErr else {
            AudioHardwareDestroyProcessTap(tap)
            throw Failure("creating the aggregate device failed", err)
        }
        aggregateID = aggID
        sampleRate = CA.nominalRate(aggID) ?? CA.nominalRate(output) ?? 48000

        guard let d = tb_dsp_create(sampleRate) else { throw Failure("out of memory") }
        dsp = d
    }

    func setParams(_ p: tb_dsp_params) {
        var p = p
        tb_dsp_set_params(dsp, &p)
    }

    func start() throws {
        let dsp = self.dsp
        var proc: AudioDeviceIOProcID?
        let err = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, nil) { _, inData, _, outData, _ in
            TapSession.render(dsp, inData, outData)
        }
        guard err == noErr, let proc else { throw Failure("creating the audio callback failed", err) }
        procID = proc
        let s = AudioDeviceStart(aggregateID, proc)
        guard s == noErr else { throw Failure("starting audio failed", s) }
    }

    func stop() {
        if let p = procID {
            AudioDeviceStop(aggregateID, p)
            AudioDeviceDestroyIOProcID(aggregateID, p)
            procID = nil
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID); aggregateID = AudioObjectID(kAudioObjectUnknown) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID); tapID = AudioObjectID(kAudioObjectUnknown) }
    }

    deinit {
        stop()
        tb_dsp_destroy(dsp)
    }

    /// Realtime audio thread. The tap's stereo stream is the aggregate's last input stream
    /// (sub-device inputs, if any, come first); the speakers are the output.
    private static func render(_ dsp: OpaquePointer, _ inData: UnsafePointer<AudioBufferList>,
                               _ outData: UnsafeMutablePointer<AudioBufferList>) {
        let outs = UnsafeMutableAudioBufferListPointer(outData)
        for b in outs { if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) } }

        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
        guard ins.count > 0, outs.count > 0 else { return }

        // Input: one interleaved buffer (2+ channels) or two mono buffers.
        var inL: UnsafePointer<Float>?, inR: UnsafePointer<Float>?, inStride = 1, inFrames = 0
        let last = ins[ins.count - 1]
        if last.mNumberChannels >= 2, let p = last.mData?.assumingMemoryBound(to: Float.self) {
            inStride = Int(last.mNumberChannels)
            inL = UnsafePointer(p); inR = UnsafePointer(p + 1)
            inFrames = Int(last.mDataByteSize) / (4 * inStride)
        } else if ins.count >= 2, let r = last.mData?.assumingMemoryBound(to: Float.self),
                  let l = ins[ins.count - 2].mData?.assumingMemoryBound(to: Float.self) {
            inL = UnsafePointer(l); inR = UnsafePointer(r)
            inFrames = Int(last.mDataByteSize) / 4
        } else if let p = last.mData?.assumingMemoryBound(to: Float.self) {   // mono tap
            inL = UnsafePointer(p); inR = UnsafePointer(p)
            inFrames = Int(last.mDataByteSize) / 4
        }

        // Output: first buffer, interleaved (channels 0/1) or the first two mono buffers.
        var outL: UnsafeMutablePointer<Float>?, outR: UnsafeMutablePointer<Float>?, outStride = 1, outFrames = 0
        let first = outs[0]
        if first.mNumberChannels >= 2, let p = first.mData?.assumingMemoryBound(to: Float.self) {
            outStride = Int(first.mNumberChannels)
            outL = p; outR = p + 1
            outFrames = Int(first.mDataByteSize) / (4 * outStride)
        } else if outs.count >= 2, let l = first.mData?.assumingMemoryBound(to: Float.self),
                  let r = outs[1].mData?.assumingMemoryBound(to: Float.self) {
            outL = l; outR = r
            outFrames = Int(first.mDataByteSize) / 4
        }

        guard let iL = inL, let iR = inR, let oL = outL, let oR = outR else { return }
        let frames = min(inFrames, outFrames)
        guard frames > 0 else { return }
        tb_dsp_process(dsp, iL, iR, Int32(inStride), oL, oR, Int32(outStride), Int32(frames))
    }
}

// MARK: - Core Audio property helpers

enum CA {
    static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ initial: T) -> T? {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var v = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func defaultOutputDevice() -> AudioObjectID? {
        guard let id: AudioObjectID = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                                          kAudioObjectPropertyScopeGlobal, AudioObjectID(0)), id != 0 else { return nil }
        return id
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var s: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &s) == noErr, let v = s else { return nil }
        return v.takeRetainedValue() as String
    }

    static func uid(_ dev: AudioObjectID) -> String? { string(dev, kAudioDevicePropertyDeviceUID) }
    static func name(_ dev: AudioObjectID) -> String? { string(dev, kAudioObjectPropertyName) }
    static func transport(_ dev: AudioObjectID) -> UInt32? { get(dev, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0)) }
    static func dataSource(_ dev: AudioObjectID) -> UInt32? { get(dev, kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput, UInt32(0)) }
    static func nominalRate(_ dev: AudioObjectID) -> Double? { get(dev, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(0)) }

    @available(macOS 14.0, *)
    static func processObject(pid: pid_t) -> AudioObjectID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var p = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a,
                                             UInt32(MemoryLayout<pid_t>.size), &p, &size, &obj)
        return err == noErr && obj != kAudioObjectUnknown ? obj : nil
    }

    static func fourCC(_ s: OSStatus) -> String {
        let u = UInt32(bitPattern: s)
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((u >> UInt32($0)) & 0xFF))) }
        return chars.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ") }) ? "'\(String(chars))'" : "\(s)"
    }
}

// MARK: - System Audio Recording permission (kTCCServiceAudioCapture)

/// There is no public API to check or request this permission, and creating a tap does not
/// reliably show the prompt (a denied tap just returns silence). TCC's own preflight/request
/// calls do, so they are loaded at runtime; if they ever disappear we assume "authorized"
/// and fall back to the tap's own behaviour.
enum AudioCapturePermission {
    enum Status { case authorized, denied, unknown }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static var status: Status {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .authorized }
        switch unsafeBitCast(sym, to: Preflight.self)(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .unknown
        }
    }

    private static var requesting = false

    /// Forgets this app's decision (no admin rights needed for your own app's entry).
    static func reset() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "AudioCapture", Bundle.main.bundleIdentifier ?? "local.thinkbook.Toolbox"]
        try? p.run()
        p.waitUntilExit()
    }

    /// Shows the macOS prompt once; calls back on the main actor.
    @MainActor static func request(_ done: @escaping @MainActor (Bool) -> Void) {
        guard !requesting else { return }
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { done(true); return }
        requesting = true
        unsafeBitCast(sym, to: Request.self)(service, nil) { granted in
            DispatchQueue.main.async { MainActor.assumeIsolated { requesting = false; done(granted) } }
        }
    }
}

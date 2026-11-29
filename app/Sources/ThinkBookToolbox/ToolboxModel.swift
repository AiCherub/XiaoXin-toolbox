import Foundation
import ServiceManagement
import ThinkBookKit
import ThinkBookAudio

@MainActor
final class ToolboxModel: ObservableObject {
    @Published private(set) var state = ToolboxState()
    @Published private(set) var battery: BatteryInfo?
    @Published private(set) var machine = MachineInfo.read()
    @Published private(set) var driverError: String?
    @Published var lastError: String?

    @Published var reapplyPerformanceAtLaunch: Bool {
        didSet { UserDefaults.standard.set(reapplyPerformanceAtLaunch, forKey: "reapplyPerformance") }
    }
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    private var device: ThinkBook?
    private var timer: Timer?
    private var muteSync: MuteSync?
    @Published private(set) var muteLightsAvailable = false
    @Published var syncMuteKeys: Bool {
        didSet { UserDefaults.standard.set(syncMuteKeys, forKey: "syncMuteKeys"); updateMuteSync() }
    }

    /// Read from macOS's shortcut settings, so it also reflects changes made in System Settings.
    @Published private(set) var screenshotKeys = ScreenshotKeys.isOn
    func setScreenshotKeys(_ on: Bool) {
        ScreenshotKeys.set(on)
        screenshotKeys = ScreenshotKeys.isOn
    }

    init() {
        reapplyPerformanceAtLaunch = UserDefaults.standard.bool(forKey: "reapplyPerformance")
        syncMuteKeys = UserDefaults.standard.object(forKey: "syncMuteKeys") as? Bool ?? true
        connect()
        if reapplyPerformanceAtLaunch,
           let raw = UserDefaults.standard.string(forKey: "performanceMode"),
           let mode = PerformanceMode(rawValue: raw) {
            setPerformance(mode)
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }

        speakerProfile = SpeakerProfile(rawValue: UserDefaults.standard.string(forKey: "speakerProfile") ?? "") ?? .dynamic
        speakerEQ.profile = speakerProfile
        speakerEQ.onStatus = { [weak self] s in self?.speakerStatus = s }
        speakerTuning = UserDefaults.standard.bool(forKey: "speakerTuning")
        speakerEQ.setEnabled(speakerTuning)   // didSet does not run inside init
    }

    // MARK: Speaker tuning (Dolby replacement)

    private let speakerEQ = SpeakerEQ()
    func askSpeakerPermissionAgain() { speakerEQ.askPermissionAgain() }
    @Published private(set) var speakerStatus: SpeakerEQStatus = .off
    @Published var speakerTuning = false {
        didSet {
            UserDefaults.standard.set(speakerTuning, forKey: "speakerTuning")
            speakerEQ.setEnabled(speakerTuning)
        }
    }
    @Published var speakerProfile: SpeakerProfile = .dynamic {
        didSet {
            UserDefaults.standard.set(speakerProfile.rawValue, forKey: "speakerProfile")
            speakerEQ.profile = speakerProfile
        }
    }

    var isConnected: Bool { device != nil }

    func connect() {
        do {
            device = try ThinkBook()
            driverError = nil
            updateMuteSync()
        } catch {
            device = nil
            driverError = "\(error)"
        }
    }

    func refresh() {
        if device == nil { connect() }
        battery = BatteryInfo.read()
        screenshotKeys = ScreenshotKeys.isOn
        if let d = device { state = d.readState() }
    }

    private func run(_ action: (ThinkBook) throws -> Void) {
        guard let d = device else { lastError = driverError; return }
        do {
            try action(d)
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        state = d.readState()
    }

    func setConservation(_ on: Bool) { run { try $0.setConservationMode(on) } }
    func setRapidCharge(_ on: Bool) { run { try $0.setRapidCharge(on) } }
    func setFnLock(_ on: Bool) { run { try $0.setFnLock(on) } }
    func setAlwaysOnUSB(_ on: Bool) { run { try $0.setAlwaysOnUSB(on) } }
    func setBacklight(_ level: KeyboardBacklight) { run { try $0.setKeyboardBacklight(level) } }

    func setPerformance(_ mode: PerformanceMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: "performanceMode")
        run { try $0.setPerformanceMode(mode) }
    }

    /// Mute keys (F1/F4) and their lights follow macOS's speaker and microphone mute.
    private func updateMuteSync() {
        muteSync?.stop(); muteSync = nil
        guard let d = device else { muteLightsAvailable = false; return }
        let sync = MuteSync(vpc: d.vpc)
        muteLightsAvailable = sync.available
        guard syncMuteKeys, sync.available else { return }
        sync.start()
        muteSync = sync
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = L("Launch at login: %@", error.localizedDescription)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

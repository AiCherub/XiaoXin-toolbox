import Foundation
import AppKit
import ServiceManagement
import ThinkBookKit
import ThinkBookAudio
import WidgetKit

@MainActor
final class ToolboxModel: ObservableObject {
    @Published private(set) var state = ToolboxState() { didSet { publishWidget() } }
    @Published private(set) var battery: BatteryInfo?
    /// CPU/GPU temperature and fans from the EC (nil with kext < 1.2.0).
    @Published private(set) var sensors: Sensors? { didSet { publishWidget() } }
    @Published private(set) var machine = MachineInfo.read()
    @Published private(set) var driverError: String?
    @Published var lastError: String?

    @Published var reapplyPerformanceAtLaunch: Bool {
        didSet { UserDefaults.standard.set(reapplyPerformanceAtLaunch, forKey: "reapplyPerformance") }
    }
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    @Published private(set) var shortcuts: [ShortcutAction: ShortcutBinding] = [:]
    @Published private(set) var failedShortcuts: Set<ShortcutAction> = []
    @Published private(set) var hardwareHotkeyDriverLoaded = false
    @Published private(set) var touchpadDisabled = false
    @Published private(set) var airplaneModeOn = false
    @Published var shortcutNotice: String?

    /// When non-nil (during Settings shortcut recording), captures hardware VPC/WMI events instead of executing them.
    var onHardwareEventForRecorder: ((ShortcutBinding) -> Bool)?

    private var device: ThinkBook?
    private var timer: Timer?
    private var muteSync: MuteSync?
    private var hotkeyTimer: Timer?
    private var vpcEvents: KextEventListener?
    private var vpcBitEvents: KextEventListener?
    private var specialKeyEvents: KextEventListener?
    private let hotKeyCenter = GlobalHotKeyCenter()
    private let airplane = AirplaneModeController()
    /// Firmware event id (EC0.WEID) the VPC device reports for Fn+Q (EC query _Q44).
    static let fnQEvent: UInt32 = 0xF4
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
        startHotkeyPopups()
        startCustomShortcuts()

        speakerProfile = SpeakerProfile(rawValue: UserDefaults.standard.string(forKey: "speakerProfile") ?? "") ?? .dynamic
        // The short-lived per-app Auto mode was folded into the adaptive Dynamic mode.
        if UserDefaults.standard.bool(forKey: "speakerAuto") { speakerProfile = .dynamic }
        UserDefaults.standard.removeObject(forKey: "speakerAuto")
        applySpeakerProfile()
        speakerEQ.onStatus = { [weak self] s in self?.speakerStatus = s }
        speakerEQ.onDynamicContent = { [weak self] c in self?.dynamicContent = c }
        speakerOutputIsBuiltIn = speakerEQ.outputIsBuiltInSpeakers
        speakerEQ.onOutputChange = { [weak self] v in self?.speakerOutputIsBuiltIn = v }
        speakerTuning = UserDefaults.standard.bool(forKey: "speakerTuning")
        speakerEQ.setEnabled(speakerTuning)   // didSet does not run inside init
        startUpdateChecks()
    }

    // MARK: Speaker tuning (Dolby replacement)

    private let speakerEQ = SpeakerEQ()
    func askSpeakerPermissionAgain() { speakerEQ.askPermissionAgain() }
    @Published private(set) var speakerStatus: SpeakerEQStatus = .off
    /// What the adaptive Dynamic mode hears (speech / music / mixed), while it runs.
    @Published private(set) var dynamicContent: DynamicContent?
    /// The tuning switch is greyed out on any other output (it keeps its on/off setting).
    @Published private(set) var speakerOutputIsBuiltIn = true
    @Published var speakerTuning = false {
        didSet {
            UserDefaults.standard.set(speakerTuning, forKey: "speakerTuning")
            speakerEQ.setEnabled(speakerTuning)
            applySpeakerProfile()
            publishWidget()
        }
    }
    @Published var speakerProfile: SpeakerProfile = .dynamic {
        didSet {
            UserDefaults.standard.set(speakerProfile.rawValue, forKey: "speakerProfile")
            applySpeakerProfile()
            publishWidget()
        }
    }

    private func applySpeakerProfile() {
        speakerEQ.profile = speakerProfile
        publishWidget()
    }

    // MARK: Updates (GitHub releases, installed from inside the app)

    @Published private(set) var update: AppRelease?
    @Published private(set) var updateStatus: String?
    @Published private(set) var updating = false
    private var dismissedUpdate: String?
    private var updateTimer: Timer?

    func startUpdateChecks() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.checkForUpdates() }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForUpdates() }
        }
    }

    /// Automatic checks are silent unless they find a release you haven't put off with "Later";
    /// then the Software Update dialog opens. A user-initiated check always opens it.
    func checkForUpdates(userInitiated: Bool = false) {
        guard !updating else { UpdateWindow.shared.show(self); return }
        if userInitiated {
            dismissedUpdate = nil
            updateStatus = L("Checking for updates…")
            UpdateWindow.shared.show(self)
        }
        Task { @MainActor in
            do {
                let r = try await Updater.check()
                update = r
                updateStatus = (r == nil && userInitiated) ? L("XiaoXin Toolbox is up to date.") : nil
                if let r, userInitiated || r.version != dismissedUpdate { UpdateWindow.shared.show(self) }
            } catch {
                if userInitiated { update = nil; updateStatus = "\(error)" }
            }
        }
    }

    func installUpdate() {
        guard let r = update, !updating else { return }
        updating = true
        Task { @MainActor in
            do {
                try await Updater.install(r) { s in Task { @MainActor [weak self] in self?.updateStatus = s } }
                updateStatus = L("Restarting…")
                try? await Task.sleep(nanoseconds: 300_000_000)
                NSApplication.shared.terminate(nil)
            } catch {
                updating = false
                updateStatus = "\(error)"
            }
        }
    }

    /// "Later": don't pop up again for this version until the next launch (the version label in
    /// the panel stays highlighted, so it's one click away).
    func dismissUpdate() {
        dismissedUpdate = update?.version
        updateStatus = nil
    }

    // MARK: Desktop widget

    /// Saves what the widget shows and asks WidgetKit to redraw, but only when something changed
    /// (the file write is skipped otherwise), so the widget's reload budget isn't wasted.
    private func publishWidget() {
        // The widget no longer shows the battery (the menu bar does), so battery values are left
        // out: otherwise every 1% change would rewrite the file and redraw the widget.
        var s = WidgetSnapshot()
        s.performanceMode = state.performanceMode?.rawValue
        s.conservationMode = state.conservationMode
        s.rapidCharge = state.rapidCharge
        s.speakerTuning = speakerTuning
        s.speakerProfile = speakerProfile.rawValue
        s.cpuTempC = sensors?.cpuTempC
        s.gpuTempC = sensors?.gpuTempC
        s.fan1RPM = sensors?.fan1RPM
        s.fan2RPM = sensors?.fan2RPM
        s.updated = Date()
        guard s.write() else { return }
        // Temperatures and fans change all the time; redrawing the widget for each change
        // would use up its daily reload budget. Settings changes redraw at once, sensor-only
        // changes at most every 5 minutes (the widget also refreshes itself on that schedule).
        var withoutSensors = s
        withoutSensors.cpuTempC = nil; withoutSensors.gpuTempC = nil
        withoutSensors.fan1RPM = nil; withoutSensors.fan2RPM = nil; withoutSensors.updated = .distantPast
        if withoutSensors != lastWidgetSettings || Date().timeIntervalSince(lastWidgetReload) > 300 {
            lastWidgetSettings = withoutSensors
            lastWidgetReload = Date()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    private var lastWidgetSettings: WidgetSnapshot?
    private var lastWidgetReload = Date.distantPast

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
        if let d = device {
            updateState(d.readState())
            sensors = d.readSensors()
        } else {
            sensors = Sensors.readFromSMC()
        }
    }

    // MARK: Hotkey popups

    /// Fn+Space and Fn+Esc are handled by the keyboard controller itself, so their result is
    /// polled (twice a second) and shown when it changes. Changes made from the panel go through
    /// run(), which updates `state` first, so they don't pop up.
    private func startHotkeyPopups() {
        hotkeyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let d = self.device else { return }
                self.updateState(d.readState())
            }
        }
        vpcEvents = KextEventListener(.vpc) { [weak self] weid in
            Task { @MainActor in self?.handleVPCEvent(weid) }
        }
        vpcBitEvents = KextEventListener(.vpcBit) { [weak self] packed in
            Task { @MainActor in self?.handleVPCBitEvent(packed) }
        }
        specialKeyEvents = KextEventListener(.specialKey) { [weak self] code in
            Task { @MainActor in self?.handleSpecialKeyEvent(code) }
        }
        hardwareHotkeyDriverLoaded = (vpcBitEvents != nil || specialKeyEvents != nil)
    }

    // MARK: Unified customizable shortcuts

    private func startCustomShortcuts() {
        shortcuts = ShortcutStore.load()
        hotKeyCenter.onTrigger = { [weak self] action in
            Task { @MainActor in self?.performShortcutAction(action) }
        }
        applyShortcuts()
        airplaneModeOn = airplane.isOn
        airplane.refreshStateAsync { [weak self] on in
            Task { @MainActor in self?.airplaneModeOn = on }
        }
    }

    private func applyShortcuts() {
        var effective = shortcuts
        // Preserve ThinkBook 16p Gen 4's SSDT-PS2K-MicMute (F4 -> F20) out of the box when no
        // custom mic-mute shortcut is configured and another action hasn't claimed F20.
        if syncMuteKeys,
           effective[.toggleMicMute] == nil,
           !effective.values.contains(.legacyMicMuteF20) {
            effective[.toggleMicMute] = .legacyMicMuteF20
        }
        hotKeyCenter.apply(effective)
        failedShortcuts = hotKeyCenter.failedActions.filter { shortcuts[$0] != nil }
    }

    func setShortcutRecording(_ recording: Bool) {
        hotKeyCenter.isSuspended = recording
        if !recording {
            failedShortcuts = hotKeyCenter.failedActions.filter { shortcuts[$0] != nil }
        }
    }

    func setShortcut(_ binding: ShortcutBinding?, for action: ShortcutAction) {
        shortcutNotice = nil
        if let binding {
            if let existing = shortcuts.first(where: { $0.key != action && $0.value == binding })?.key {
                shortcuts.removeValue(forKey: existing)
                shortcutNotice = L("Moved %@ from %@ to %@", binding.displayString, existing.title, action.title)
            }
            shortcuts[action] = binding
        } else {
            shortcuts.removeValue(forKey: action)
        }
        ShortcutStore.save(shortcuts)
        applyShortcuts()
    }

    func clearAllShortcuts() {
        shortcuts.removeAll()
        shortcutNotice = nil
        ShortcutStore.save(shortcuts)
        applyShortcuts()
    }

    /// Populates standard Lenovo IdeaPad/XiaoXin/ThinkBook VPC2004 hardware hotkeys for any unset actions.
    func loadLenovoHardwareDefaults() {
        for (action, binding) in ShortcutBinding.lenovoVPCDefaults {
            if shortcuts[action] == nil && !shortcuts.values.contains(binding) {
                shortcuts[action] = binding
            }
        }
        shortcutNotice = L("Loaded standard Lenovo VPC hardware shortcuts.")
        ShortcutStore.save(shortcuts)
        applyShortcuts()
    }

    func flipTouchpadState() {
        touchpadDisabled.toggle()
    }

    func cyclePerformanceMode() {
        if state.performanceMode == nil { refresh() }
        guard let current = state.performanceMode else { return }
        let all = PerformanceMode.allCases
        let next = all[((all.firstIndex(of: current) ?? 0) + 1) % all.count]
        setPerformance(next)
        HUD.shared.show(.power(next))
    }

    func performShortcutAction(_ action: ShortcutAction) {
        switch action {
        case .cyclePowerMode:
            cyclePerformanceMode()

        case .toggleMicMute:
            AudioMute.toggle(input: true)
            muteSync?.reassert()
            if let muted = AudioMute.isMuted(input: true) {
                HUD.shared.show(.mic(muted: muted))
            }

        case .touchpadNotice:
            touchpadDisabled.toggle()
            HUD.shared.show(.touchpad(disabled: touchpadDisabled))

        case .airplaneMode:
            let nextOn = airplane.toggle { [weak self] finalOn in
                Task { @MainActor in self?.airplaneModeOn = finalOn }
            }
            airplaneModeOn = nextOn
            HUD.shared.show(.airplaneMode(on: nextOn))

        case .openSettings:
            SystemActions.openSystemSettings()

        case .lockScreen:
            SystemActions.lockScreen()

        case .screenMirroring:
            if !SystemActions.openControlCenterScreenMirroring() {
                HUD.shared.show(.accessibilityNeeded(title: action.title))
            }

        case .toggleToolboxPanel:
            togglePanel()
        }
    }

    func togglePanel() {
        if let extraWindow = NSApp.windows.first(where: { $0.className.contains("MenuBarExtra") && $0.isVisible }) {
            extraWindow.close()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        if let button = Self.findStatusBarButton() {
            button.performClick(nil)
        }
    }

    private static func findStatusBarButton() -> NSStatusBarButton? {
        for w in NSApp.windows where w.className.contains("NSStatusBarWindow") {
            if let btn = findSubview(ofType: NSStatusBarButton.self, in: w.contentView) {
                return btn
            }
        }
        return nil
    }

    private static func findSubview<T: NSView>(ofType type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T { return match }
        for sub in view.subviews {
            if let found = findSubview(ofType: type, in: sub) { return found }
        }
        return nil
    }

    private func updateState(_ new: ToolboxState) {
        let old = state
        guard new != old else { return }
        state = new
        if let on = new.fnLock, let was = old.fnLock, on != was { HUD.shared.show(.fnLock(on)) }
        if let l = new.keyboardBacklight, let was = old.keyboardBacklight, l != was {
            HUD.shared.show(.backlight(l, levels: new.keyboardBacklightLevels))
        }
        if let m = new.performanceMode, let was = old.performanceMode, m != was { HUD.shared.show(.power(m)) }
    }

    /// Hardware VPC event (e.g. Fn+Q -> WEID 0xF4). Supports recorder capture, custom bindings,
    /// and the default Fn+Q power-mode cycle.
    private func handleVPCEvent(_ weid: UInt32) {
        let binding = ShortcutBinding.vpcEvent(code: weid)
        if let capture = onHardwareEventForRecorder, capture(binding) { return }
        if let action = shortcuts.first(where: { $0.value == binding })?.key {
            performShortcutAction(action)
            return
        }
        if weid == Self.fnQEvent {
            cyclePerformanceMode()
        }
    }

    /// Hardware IdeaPad/ThinkBook VPC bitmask event (from VPCR/VPCW).
    private func handleVPCBitEvent(_ packed: UInt32) {
        let parsed = ShortcutBinding.fromVPCBit(packed: packed)
        // Ignore AC/brightness/backlight bits (1, 4, 12) so they don't hijack shortcut recording.
        if parsed.bit == 1 || parsed.bit == 4 || parsed.bit == 12 { return }

        if let capture = onHardwareEventForRecorder, capture(parsed.binding) { return }

        if let action = shortcuts.first(where: { $0.value.matchesVPCBit(bit: parsed.bit, data: parsed.data) })?.key {
            if action == .touchpadNotice && parsed.bit == 5 {
                // Bit 5 carries real hardware touchpad state: 0 = disabled, 1 = enabled.
                touchpadDisabled = (parsed.data == 0)
                HUD.shared.show(.touchpad(disabled: touchpadDisabled))
            } else {
                performShortcutAction(action)
            }
            return
        }

        // Default Fn+Q fallback when user hasn't bound a custom shortcut for cyclePowerMode.
        if parsed.bit == 0 && (parsed.data == 0x01 || parsed.data == 0x40) && shortcuts[.cyclePowerMode] == nil {
            cyclePerformanceMode()
        }
    }

    /// Hardware WMIU/WMIL special-key event (`_WED`). Supports recorder capture and custom bindings.
    private func handleSpecialKeyEvent(_ code: UInt32) {
        let binding = ShortcutBinding.specialKey(code: code)
        if let capture = onHardwareEventForRecorder, capture(binding) { return }
        if let action = shortcuts.first(where: { $0.value == binding })?.key {
            performShortcutAction(action)
        }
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

    /// Mute keys (F1/F4) lights follow macOS's speaker and microphone mute.
    private func updateMuteSync() {
        muteSync?.stop(); muteSync = nil
        applyShortcuts()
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

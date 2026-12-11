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
    /// Motherboard/CPU/GPU/Charger temperatures and fans from the EC.
    @Published private(set) var sensors: Sensors? { didSet { publishWidget() } }
    @Published private(set) var sensorHistory: [SensorSample] = []
    /// The system's total upload/download rate, sampled once a second.
    @Published private(set) var network: NetworkSample?
    @Published private(set) var networkHistory: [NetworkSample] = []
    /// False only while the system's interface counters can't be read at all.
    @Published private(set) var networkAvailable = false
    /// CPU and RAM usage percentage, sampled once a second.
    @Published private(set) var cpuUsage: Double?
    @Published private(set) var ramUsage: Double?
    @Published private(set) var machine = MachineInfo.read()
    @Published private(set) var driverError: String?
    @Published var lastError: String?

    @Published var reapplyPerformanceAtLaunch: Bool {
        didSet { UserDefaults.standard.set(reapplyPerformanceAtLaunch, forKey: "reapplyPerformance") }
    }
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    /// Data shown to the right of the menu bar icon, in display order (Settings → Status Bar).
    @Published var statusBarItems: [StatusBarItem] {
        didSet { UserDefaults.standard.set(statusBarItems.map(\.rawValue), forKey: Self.statusBarItemsKey) }
    }
    private static let statusBarItemsKey = "statusBarItems"

    @Published private(set) var shortcuts: [ShortcutAction: ShortcutBinding] = [:]
    @Published private(set) var failedShortcuts: Set<ShortcutAction> = []
    @Published private(set) var hardwareHotkeyDriverLoaded = false
    @Published private(set) var touchpadDisabled = false
    @Published private(set) var airplaneModeOn = false
    @Published var shortcutNotice: String?

    /// When non-nil (during Settings shortcut recording), captures hardware VPC/WMI events instead of executing them.
    var onHardwareEventForRecorder: ((ShortcutBinding) -> Bool)?

    private var device: ThinkBook?
    private var batteryIdentity: ECBatteryIdentity?
    private var inferredBacklight: KeyboardBacklight = .off
    private var pendingBacklightSync = false
    private var lastExternalConnected: Bool?
    private var suppressFnLockHUDUntil: Date = .distantPast
    private var suppressPerformanceHUDUntil: Date = .distantPast
    /// Hotkey triggers are ignored until this time, so a synthetic ⌘R re-entering the hotkey path can't loop.
    private var suppressShortcutTriggersUntil: Date = .distantPast
    private var delayedSyncWork: DispatchWorkItem?
    private var timer: Timer?
    private var hotkeyTimer: Timer?
    private var vpcEvents: KextEventListener?
    private var vpcBitEvents: KextEventListener?
    private var specialKeyEvents: KextEventListener?
    private let hotKeyCenter = GlobalHotKeyCenter()
    private let airplane = AirplaneModeController()
    /// Firmware event id (EC0.WEID) the VPC device reports for Fn+Q (EC query _Q44).
    static let fnQEvent: UInt32 = 0xF4
    private static let maxHistoryDuration: TimeInterval = 5 * 60
    private static let maxHistorySamples = 180
    private var fastTimer: Timer?
    private var lastNetwork: (counters: NetworkCounters, uptime: TimeInterval)?
    private static let maxNetworkHistoryDuration: TimeInterval = 5 * 60
    private static let maxNetworkSamples = 300

    init() {
        reapplyPerformanceAtLaunch = UserDefaults.standard.bool(forKey: "reapplyPerformance")
        statusBarItems = Self.loadStatusBarItems()
        connect()
        lastExternalConnected = currentACConnected()
        if reapplyPerformanceAtLaunch,
           let raw = UserDefaults.standard.string(forKey: "performanceMode"),
           let mode = PerformanceMode(rawValue: raw) {
            setPerformance(mode)
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        startFastSampling()
        startHotkeyPopups()
        startCustomShortcuts()
        AudioMute.startMonitoring()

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
            let d = try ThinkBook()
            device = d
            driverError = nil
            if batteryIdentity == nil {
                batteryIdentity = d.readBatteryIdentity()
            }
            if let enabled = d.readTouchpadEnabled() {
                touchpadDisabled = !enabled
            }
        } catch {
            device = nil
            driverError = "\(error)"
        }
    }

    func refresh() {
        if device == nil { connect() }
        let newSensors: Sensors?
        if let d = device {
            updateState(d.readState())
            newSensors = d.readSensors()
            if batteryIdentity == nil {
                batteryIdentity = d.readBatteryIdentity()
            }
            if let enabled = d.readTouchpadEnabled() {
                touchpadDisabled = !enabled
            }
        } else {
            newSensors = Sensors.readFromSMC()
        }
        sensors = newSensors
        let newBattery = BatteryInfo.read(identity: batteryIdentity, sensors: newSensors)
        battery = newBattery
        if let ext = device?.readACPresent() ?? newBattery?.externalConnected {
            lastExternalConnected = ext
        }
        if (newSensors?.hasTemperature == true)
            || (newSensors?.hasFans == true)
            || newSensors?.battVoltageMV != nil
            || newSensors?.battCurrentMA != nil
            || newBattery?.voltageMV != nil
            || newBattery?.amperageMA != nil {
            appendSensorHistory(sensors: newSensors, battery: newBattery)
        }
    }

    private func appendSensorHistory(sensors s: Sensors?, battery b: BatteryInfo?) {
        let now = Date()
        if let last = sensorHistory.last, now.timeIntervalSince(last.time) < 2.0 {
            return
        }
        sensorHistory.append(SensorSample(
            time: now,
            mbTempC: s?.mbTempC,
            cpuTempC: s?.cpuTempC,
            gpuTempC: s?.gpuTempC.flatMap { $0 > 0 ? $0 : nil },
            fan1RPM: s?.fan1RPM,
            fan2RPM: s?.fan2RPM,
            battVoltageMV: s?.battVoltageMV ?? b?.voltageMV,
            battCurrentMA: s?.battCurrentMA ?? b?.amperageMA
        ))
        let cutoff = now.addingTimeInterval(-Self.maxHistoryDuration)
        sensorHistory.removeAll { $0.time < cutoff }
        if sensorHistory.count > Self.maxHistorySamples {
            sensorHistory.removeFirst(sensorHistory.count - Self.maxHistorySamples)
        }
    }

    var historySpanSeconds: Int {
        guard let first = sensorHistory.first, let last = sensorHistory.last else { return 0 }
        return min(Int(Self.maxHistoryDuration), max(0, Int(last.time.timeIntervalSince(first.time).rounded())))
    }

    // MARK: Live rates (network, CPU, GPU)

    /// Samples the fast-changing readings once a second. The panel shows the live network rate,
    /// and the chart keeps the last 5 minutes even while the panel is closed; the status bar
    /// can also show the CPU and RAM usage.
    private func startFastSampling() {
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleFastMetrics() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)   // keep sampling while the panel is in use
        fastTimer = t
        sampleFastMetrics()   // baseline for the first rates
    }

    private func sampleFastMetrics() {
        sampleNetwork()
        cpuUsage = CPUUsage.sample()
        ramUsage = RAMUsage.read()
    }

    private func sampleNetwork() {
        guard let counters = NetworkCounters.read() else { return }
        networkAvailable = true
        let uptime = ProcessInfo.processInfo.systemUptime
        defer { lastNetwork = (counters, uptime) }
        guard let last = lastNetwork else { return }
        let dt = uptime - last.uptime
        guard dt > 0 else { return }
        let delta = counters.delta(since: last.counters)
        let sample = NetworkSample(time: Date(),
                                   upBytesPerSec: Double(delta.bytesOut) / dt,
                                   downBytesPerSec: Double(delta.bytesIn) / dt)
        network = sample
        networkHistory.append(sample)
        let cutoff = sample.time.addingTimeInterval(-Self.maxNetworkHistoryDuration)
        networkHistory.removeAll { $0.time < cutoff }
        if networkHistory.count > Self.maxNetworkSamples {
            networkHistory.removeFirst(networkHistory.count - Self.maxNetworkSamples)
        }
    }

    var networkHistorySpanSeconds: Int {
        guard let first = networkHistory.first, let last = networkHistory.last else { return 0 }
        return min(Int(Self.maxNetworkHistoryDuration), max(0, Int(last.time.timeIntervalSince(first.time).rounded())))
    }

    // MARK: Status bar

    /// No saved choice yet (first launch): show the battery level.
    private static func loadStatusBarItems() -> [StatusBarItem] {
        guard let raw = UserDefaults.standard.stringArray(forKey: statusBarItemsKey) else { return [.battery] }
        // Keep the saved order; drop duplicates and anything no longer known.
        var seen: Set<StatusBarItem> = []
        return raw.compactMap { StatusBarItem(rawValue: $0) }.filter { seen.insert($0).inserted }
    }

    /// A newly enabled item goes to the end of the status bar text.
    func setStatusBarItem(_ item: StatusBarItem, enabled: Bool) {
        if enabled {
            if !statusBarItems.contains(item) { statusBarItems.append(item) }
        } else {
            statusBarItems.removeAll { $0 == item }
        }
    }

    func moveStatusBarItem(_ item: StatusBarItem, by offset: Int) {
        guard let from = statusBarItems.firstIndex(of: item) else { return }
        let to = from + offset
        guard statusBarItems.indices.contains(to) else { return }
        statusBarItems.swapAt(from, to)
    }

    /// Inserts or moves `item` to `insertionIndex` (slot index before removing `item`).
    func insertOrMoveStatusBarItem(_ item: StatusBarItem, to insertionIndex: Int) {
        var updated = statusBarItems
        var target = max(0, min(insertionIndex, updated.count))
        if let existing = updated.firstIndex(of: item) {
            if existing == target || existing + 1 == target { return }
            updated.remove(at: existing)
            if existing < target { target -= 1 }
            updated.insert(item, at: target)
        } else {
            updated.insert(item, at: target)
        }
        statusBarItems = updated
    }

    /// The text next to the menu bar icon; items without a reading right now are left out.
    var statusBarText: String {
        statusBarItems.compactMap { $0.text(in: self) }.joined(separator: " · ")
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
        hotKeyCenter.apply(shortcuts)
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

    /// Populates default XiaoXin hardware hotkeys for any unset actions.
    func loadLenovoHardwareDefaults() {
        for (action, binding) in ShortcutBinding.lenovoVPCDefaults {
            if shortcuts[action] == nil && !shortcuts.values.contains(binding) {
                shortcuts[action] = binding
            }
        }
        shortcutNotice = L("Loaded XiaoXin default shortcuts.")
        ShortcutStore.save(shortcuts)
        applyShortcuts()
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
        guard Date() >= suppressShortcutTriggersUntil else { return }
        switch action {
        case .cyclePowerMode:
            cyclePerformanceMode()

        case .toggleMicMute:
            if let muted = AudioMute.toggle(input: true) {
                HUD.shared.show(.mic(muted: muted))
            }

        case .refresh:
            // If refresh itself is bound to ⌘R, the synthetic press re-triggers the hotkey; drop that echo.
            suppressShortcutTriggersUntil = Date().addingTimeInterval(0.3)
            if !SystemActions.sendCommandR() {
                HUD.shared.show(.accessibilityNeeded(title: action.title))
            }

        case .touchpadNotice:
            if let enabled = device?.readTouchpadEnabled() {
                touchpadDisabled = !enabled
            } else {
                touchpadDisabled.toggle()
            }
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

    private func currentACConnected() -> Bool? {
        device?.readACPresent() ?? BatteryInfo.read()?.externalConnected
    }

    private func mergeInferredBacklight(_ raw: ToolboxState, allowSync: Bool) -> ToolboxState {
        guard raw.keyboardBacklightInferred3Level else { return raw }
        var s = raw
        let hwOn = (raw.keyboardBacklight != .off)
        if !hwOn {
            if inferredBacklight != .off {
                if allowSync || pendingBacklightSync {
                    pendingBacklightSync = false
                    inferredBacklight = .off
                } else {
                    // Defer 1 poll tick so the ~1 ms VPC bit 1/12 event from Fn+Space handles High -> Off cleanly.
                    pendingBacklightSync = true
                }
            } else {
                pendingBacklightSync = false
            }
        } else if inferredBacklight == .off {
            if allowSync || pendingBacklightSync {
                pendingBacklightSync = false
                inferredBacklight = .low
            } else {
                // Defer 1 poll tick so the ~1 ms VPC bit 1/12 event from Fn+Space handles Off -> Low cleanly.
                pendingBacklightSync = true
            }
        } else {
            // Preserve Low vs High on non-hotkey polls (same as YogaSMC IdeaVPC::updateKeyboard(false)).
            pendingBacklightSync = false
        }
        s.keyboardBacklight = inferredBacklight
        return s
    }

    private func updateState(_ rawNew: ToolboxState) {
        let old = state
        let isInitial = (old.rawHALS == nil && old.keyboardBacklight == nil)
        let new = mergeInferredBacklight(rawNew, allowSync: isInitial)
        guard new != old else { return }
        state = new
        let now = Date()
        if now >= suppressFnLockHUDUntil, let on = new.fnLock, let was = old.fnLock, on != was {
            HUD.shared.show(.fnLock(on))
        }
        if !new.keyboardBacklightInferred3Level,
           let l = new.keyboardBacklight, let was = old.keyboardBacklight, l != was {
            HUD.shared.show(.backlight(l, levels: new.keyboardBacklightLevels))
        }
        if now >= suppressPerformanceHUDUntil, let m = new.performanceMode, let was = old.performanceMode, m != was {
            HUD.shared.show(.power(m))
        }
    }

    /// YogaSMC-style Fn+Space 3-level tracking via VPC bit 1 / bit 12 + HALS KLST (0 -> 1 -> 2 -> 0).
    private func handleBacklightVPCBitEvent(bit: UInt16) {
        if bit == 1 {
            // VPC bit 1 is shared with AC plug/unplug on IdeaPad/XiaoXin; ignore AC state changes.
            let extNow = currentACConnected()
            if let prev = lastExternalConnected, let cur = extNow, prev != cur {
                lastExternalConnected = cur
                return
            }
            if let cur = extNow { lastExternalConnected = cur }
        }

        guard let d = device else { return }
        var fresh = d.readState()
        guard fresh.keyboardBacklightInferred3Level else { return }

        pendingBacklightSync = false
        let previous = inferredBacklight
        let hwOn = (fresh.keyboardBacklight != .off)
        let next: KeyboardBacklight
        if !hwOn {
            next = .off
        } else {
            next = (previous == .off) ? .low : .high
        }
        // Guard against any non-backlight VPC bit 1 firing while backlight remains off.
        if next == previous { return }
        inferredBacklight = next
        fresh.keyboardBacklight = next
        state = fresh
        HUD.shared.show(.backlight(next, levels: fresh.keyboardBacklightLevels))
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
        // Bit 1 / Bit 12 carry Fn+Space keyboard backlight changes (YogaSMC IdeaVPC pattern).
        if parsed.bit == 1 || parsed.bit == 12 {
            handleBacklightVPCBitEvent(bit: parsed.bit)
            return
        }
        // Ignore screen brightness bit 4 so it doesn't hijack shortcut recording.
        if parsed.bit == 4 { return }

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

    private func run(_ action: (ThinkBook) throws -> Void, optimistic: ((inout ToolboxState) -> Void)? = nil) {
        guard let d = device else { lastError = driverError; return }
        var succeeded = false
        do {
            try action(d)
            lastError = nil
            succeeded = true
        } catch {
            lastError = "\(error)"
        }
        var fresh = mergeInferredBacklight(d.readState(), allowSync: true)
        if succeeded { optimistic?(&fresh) }
        state = fresh
        // EC commands (SALS/SBMC/DYTC) may take a few milliseconds to commit; silently re-sync shortly after.
        delayedSyncWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, let d = self.device else { return }
                self.state = self.mergeInferredBacklight(d.readState(), allowSync: true)
            }
        }
        delayedSyncWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func setConservation(_ on: Bool) {
        run({ try $0.setConservationMode(on) }, optimistic: {
            $0.conservationMode = on
            if on { $0.rapidCharge = false }
        })
    }

    func setRapidCharge(_ on: Bool) {
        run({ try $0.setRapidCharge(on) }, optimistic: {
            $0.rapidCharge = on
            if on { $0.conservationMode = false }
        })
    }

    func setFnLock(_ on: Bool) {
        // SALS(0x0E/0x0F) commits asynchronously in the EC; suppress poll-driven HUD for panel clicks.
        suppressFnLockHUDUntil = Date().addingTimeInterval(2.0)
        run({ try $0.setFnLock(on) }, optimistic: { $0.fnLock = on })
    }

    func setAlwaysOnUSB(_ on: Bool) {
        run({ try $0.setAlwaysOnUSB(on) }, optimistic: { $0.alwaysOnUSB = on })
    }

    func setPerformance(_ mode: PerformanceMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: "performanceMode")
        suppressPerformanceHUDUntil = Date().addingTimeInterval(2.0)
        run({ try $0.setPerformanceMode(mode) }, optimistic: { $0.performanceMode = mode })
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

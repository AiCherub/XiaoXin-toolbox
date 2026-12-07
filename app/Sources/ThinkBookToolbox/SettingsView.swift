import SwiftUI
import AppKit
import Carbon.HIToolbox
import ThinkBookKit

// The app's Settings window (⌘, / "Settings…"). Per Apple's HIG, general and rarely changed
// options live here; the menu bar panel keeps the controls people use day to day.

struct SettingsView: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ShortcutsSettings().tabItem { Label("Shortcuts", systemImage: "command") }
            KeyboardSettings().tabItem { Label("Keyboard", systemImage: "keyboard") }
            PowerSettings().tabItem { Label("Battery", systemImage: "battery.75percent") }
        }
        .frame(width: 540)
        .environmentObject(model)
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject var model: ToolboxModel
    @AppStorage(PanelAppearance.key) private var panelAppearance = PanelAppearance.auto.rawValue

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
                Toggle("Re-apply power mode at launch", isOn: $model.reapplyPerformanceAtLaunch)
                Picker("Panel appearance", selection: $panelAppearance) {
                    ForEach(PanelAppearance.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                LabeledContent("Version") {
                    Text(verbatim: Updater.currentVersion).monospacedDigit()
                }
                HStack {
                    Spacer()
                    Button("Check for Updates…") { model.checkForUpdates(userInitiated: true) }
                        .glassButtonStyle()
                        .disabled(model.updating)
                }
            } header: {
                Text("Updates")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
private final class ShortcutRecorder: ObservableObject {
    @Published private(set) var activeAction: ShortcutAction?
    @Published private(set) var liveModifiers = ""

    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    func toggle(action: ShortcutAction, model: ToolboxModel) {
        if activeAction == action {
            stop(model: model)
        } else {
            start(action: action, model: model)
        }
    }

    func start(action: ShortcutAction, model: ToolboxModel) {
        stop(model: model)
        activeAction = action
        liveModifiers = ""
        model.setShortcutRecording(true)

        model.onHardwareEventForRecorder = { [weak self, weak model] binding in
            guard let self, let model, let current = self.activeAction else { return false }
            model.setShortcut(binding, for: current)
            self.stop(model: model)
            return true
        }

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .systemDefined]) { [weak self, weak model] event in
            guard let self, let model, let current = self.activeAction else { return event }
            switch event.type {
            case .flagsChanged:
                self.liveModifiers = ShortcutBinding.modifierSymbols(from: event.modifierFlags)
                return event

            case .keyDown:
                let mods = ShortcutBinding.carbonModifiers(from: event.modifierFlags)
                let code = event.keyCode
                // Bare Esc cancels recording without modifying the current binding.
                if code == UInt16(kVK_Escape) && mods == 0 {
                    self.stop(model: model)
                    return nil
                }
                model.setShortcut(.key(keyCode: code, modifiers: mods), for: current)
                self.stop(model: model)
                return nil

            case .systemDefined:
                if let parsed = ShortcutBinding.parseSystemDefined(event), parsed.isDown {
                    model.setShortcut(.mediaKey(keyType: parsed.keyType), for: current)
                    self.stop(model: model)
                    return nil
                }
                return event

            default:
                return event
            }
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: NSApp.keyWindow, queue: .main
        ) { [weak self, weak model] _ in
            Task { @MainActor in
                guard let self, let model, self.activeAction != nil else { return }
                self.stop(model: model)
            }
        }
    }

    func stop(model: ToolboxModel) {
        if let m = eventMonitor { NSEvent.removeMonitor(m); eventMonitor = nil }
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        model.onHardwareEventForRecorder = nil
        if activeAction != nil {
            activeAction = nil
            liveModifiers = ""
            model.setShortcutRecording(false)
        }
    }
}

private struct ShortcutsSettings: View {
    @EnvironmentObject var model: ToolboxModel
    @StateObject private var recorder = ShortcutRecorder()
    @State private var accessibilityGranted = SystemActions.hasAccessibilityPermission

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    ShortcutRow(
                        action: action,
                        binding: model.shortcuts[action],
                        isRecording: recorder.activeAction == action,
                        liveModifiers: recorder.liveModifiers,
                        hasRegistrationError: model.failedShortcuts.contains(action),
                        onRecordTap: { recorder.toggle(action: action, model: model) },
                        onClear: {
                            if recorder.activeAction == action {
                                recorder.stop(model: model)
                            } else {
                                model.setShortcut(nil, for: action)
                            }
                        }
                    )
                }
            } header: {
                Text("Custom shortcuts")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Click a button and press any single key or key combination. Press Esc to cancel.")
                    if let notice = model.shortcutNotice {
                        Text(notice).foregroundStyle(Color.accentColor)
                    }
                }
            }

            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hardware hotkey driver")
                        Text(model.hardwareHotkeyDriverLoaded
                             ? L("ThinkBookVPC event driver loaded (Fn+Q & hardware top-row keys ready)")
                             : L("Update ThinkBookVPC.kext in EFI and restart to capture Fn+Q & hardware keys"))
                            .font(.caption)
                            .foregroundStyle(model.hardwareHotkeyDriverLoaded ? Color.secondary : Color.orange)
                    }
                    Spacer()
                    Image(systemName: model.hardwareHotkeyDriverLoaded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.hardwareHotkeyDriverLoaded ? .green : .orange)
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility (Screen mirroring)")
                        Text(accessibilityGranted ? L("Granted") : L("Required to open Control Center's Screen Mirroring menu"))
                            .font(.caption)
                            .foregroundStyle(accessibilityGranted ? Color.secondary : Color.orange)
                    }
                    Spacer()
                    if !accessibilityGranted {
                        Button("Grant…") {
                            _ = SystemActions.requestAccessibilityPermission()
                            accessibilityGranted = SystemActions.hasAccessibilityPermission
                        }
                        .glassButtonStyle()
                        Button("Open Settings") {
                            SystemActions.openAccessibilitySettings()
                        }
                        .glassButtonStyle()
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Touchpad popup state")
                        Text(model.touchpadDisabled ? L("Current: Disabled") : L("Current: Enabled"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Flip State") {
                        model.flipTouchpadState()
                    }
                    .glassButtonStyle()
                }

                HStack {
                    Button("Load Lenovo Defaults") {
                        recorder.stop(model: model)
                        model.loadLenovoHardwareDefaults()
                    }
                    .glassButtonStyle()
                    Spacer()
                    Button("Clear All Shortcuts", role: .destructive) {
                        recorder.stop(model: model)
                        model.clearAllShortcuts()
                    }
                    .glassButtonStyle()
                    .disabled(model.shortcuts.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 520)
        .onAppear {
            accessibilityGranted = SystemActions.hasAccessibilityPermission
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityGranted = SystemActions.hasAccessibilityPermission
        }
        .onDisappear {
            recorder.stop(model: model)
        }
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    let binding: ShortcutBinding?
    let isRecording: Bool
    let liveModifiers: String
    let hasRegistrationError: Bool
    let onRecordTap: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: action.symbol, color: badgeColor(for: action))
            VStack(alignment: .leading, spacing: 1) {
                Text(action.title)
                Text(hasRegistrationError
                     ? L("Could not register this shortcut (may be reserved by macOS)")
                     : action.subtitle)
                    .font(.caption)
                    .foregroundStyle(hasRegistrationError ? Color.orange : Color.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Button(action: onRecordTap) {
                    Text(buttonLabel)
                        .font(.system(size: 12, weight: binding != nil || isRecording ? .semibold : .regular))
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(minWidth: 88)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isRecording
                                      ? Color.accentColor.opacity(0.18)
                                      : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isRecording
                                              ? Color.accentColor
                                              : Color(nsColor: .separatorColor),
                                              lineWidth: isRecording ? 1.5 : 1)
                        )
                        .foregroundStyle(isRecording
                                         ? Color.accentColor
                                         : (binding != nil ? Color.primary : Color.secondary))
                }
                .buttonStyle(.plain)

                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .opacity(binding != nil || isRecording ? 1 : 0)
                .disabled(binding == nil && !isRecording)
                .help(isRecording ? L("Cancel") : L("Clear"))
            }
        }
    }

    private var buttonLabel: String {
        if isRecording {
            return liveModifiers.isEmpty ? L("Press key…") : "\(liveModifiers)…"
        }
        return binding?.displayString ?? L("Record")
    }

    private func badgeColor(for action: ShortcutAction) -> Color {
        switch action {
        case .cyclePowerMode: return .orange
        case .toggleMicMute: return .red
        case .touchpadNotice: return .indigo
        case .airplaneMode: return .cyan
        case .openSettings: return .gray
        case .lockScreen: return .purple
        case .screenMirroring: return .teal
        case .toggleToolboxPanel: return .yellow
        }
    }
}

private struct KeyboardSettings: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        Form {
            if model.muteLightsAvailable {
                Toggle(isOn: $model.syncMuteKeys) {
                    Text("Mute keys & lights")
                    Text("Key lights follow macOS mute")
                }
                .help(Text("F1/F4 mute speakers/mic; their lights follow macOS"))
            }
            Toggle(isOn: Binding(get: { model.screenshotKeys }, set: model.setScreenshotKeys)) {
                Text("Screenshot keys")
                Text("F10 copies an area (uses ⌘⇧S); PrtSc opens the toolbar")
            }
            .help(Text("F10 copies an area (takes over ⌘⇧S); PrtSc opens the screenshot toolbar"))
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Battery readouts and charging options (moved here from the menu bar panel; macOS already
/// shows the charge in the menu bar).
private struct PowerSettings: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        Form {
            Section {
                if let b = model.battery {
                    LabeledContent("Charge") { Text(b.percent.map { "\($0)%" } ?? "—").monospacedDigit() }
                    if let w = b.watts, w != 0 {
                        LabeledContent(w > 0 ? "Charging" : "Discharging") {
                            Text(String(format: "%.1f W", abs(w))).monospacedDigit()
                        }
                    }
                    LabeledContent("Health") { Text(b.healthPercent.map { "\($0)%" } ?? "—").monospacedDigit() }
                    LabeledContent("Cycles") { Text(b.cycleCount.map(String.init) ?? "—").monospacedDigit() }
                    LabeledContent("Temp") {
                        Text(b.temperatureC.map { String(format: "%.0f°C", $0) } ?? "—").monospacedDigit()
                    }
                } else {
                    Text("No AppleSmartBattery data (install SMCBatteryManager).").foregroundStyle(.secondary)
                }
            }
            Section {
                if let v = model.state.conservationMode {
                    Toggle(isOn: Binding(get: { v }, set: model.setConservation)) {
                        Text("Conservation mode")
                        Text("Stops charging at about 80%")
                    }
                    .help(Text("Stops charging at about 80% to extend battery life"))
                }
                if let v = model.state.rapidCharge {
                    Toggle(isOn: Binding(get: { v }, set: model.setRapidCharge)) {
                        Text("Rapid charge")
                        Text("Turns conservation mode off")
                    }
                    .help(Text("Faster charging; turns conservation mode off"))
                }
                if let usb = model.state.alwaysOnUSB {
                    Toggle(isOn: Binding(get: { usb }, set: model.setAlwaysOnUSB)) {
                        Text("Always-on USB")
                        Text("Charges USB devices during sleep")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The panel's Settings button. Closes the panel (so it doesn't cover the window) and brings
/// this menu-bar-only app forward before the Settings window opens.
struct OpenSettingsButton: View {
    var iconOnly = false

    var body: some View {
        if #available(macOS 14.0, *) {
            SettingsLink { label }
                .simultaneousGesture(TapGesture().onEnded { Self.prepare() })
                .help(L("Settings"))
        } else {
            Button {
                Self.prepare()
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: { label }
            .help(L("Settings"))
        }
    }

    @ViewBuilder
    private var label: some View {
        if iconOnly {
            Image(systemName: "gearshape").accessibilityLabel(Text("Settings"))
        } else {
            Text("Settings").fixedSize()
        }
    }

    static func prepare() {
        NSApp.windows.first { $0.className.contains("MenuBarExtra") }?.close()
        NSApp.activate(ignoringOtherApps: true)
    }
}

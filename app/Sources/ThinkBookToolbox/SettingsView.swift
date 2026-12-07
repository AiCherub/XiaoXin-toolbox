import SwiftUI
import AppKit
import ThinkBookKit

// The app's Settings window (⌘, / "Settings…"). Per Apple's HIG, general and rarely changed
// options live here; the menu bar panel keeps the controls people use day to day.

struct SettingsView: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            KeyboardSettings().tabItem { Label("Keyboard", systemImage: "keyboard") }
            PowerSettings().tabItem { Label("Battery", systemImage: "battery.75percent") }
        }
        .frame(width: 460)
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

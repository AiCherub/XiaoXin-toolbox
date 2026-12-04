import SwiftUI
import ThinkBookKit
import ThinkBookAudio

/// `open -a ThinkBookToolbox --args --drivers` opens the Drivers window straight away.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var driversWindow: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        // Debug: `--snapshot-drivers <file.png>` / `--snapshot-menu <file.png>` render the Drivers
        // window or the menu bar panel to a PNG and quit (add `-AppleLanguages "(zh-Hans)"` to check
        // a translation). Quit the running app first: the panel's model starts speaker tuning.
        if let i = args.firstIndex(of: "--snapshot-drivers"), i + 1 < args.count {
            snapshot(DriversView(), size: NSSize(width: 900, height: 640), to: args[i + 1]); return
        }
        if let i = args.firstIndex(of: "--snapshot-menu"), i + 1 < args.count {
            snapshot(ToolboxView().environmentObject(ToolboxModel()), size: NSSize(width: 340, height: 900), to: args[i + 1]); return
        }
        // Debug: `--update-now` checks GitHub and installs a newer release straight away,
        // printing each step (same code path as the Update button).
        if args.contains("--update-now") {
            Task { @MainActor in
                do {
                    print("current", Updater.currentVersion)
                    guard let r = try await Updater.check() else { print("up to date"); NSApp.terminate(nil); return }
                    print("found", r.version)
                    try await Updater.install(r) { print($0) }
                    print("installed; quitting for the swap")
                } catch { print("error:", error) }
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
        guard args.contains("--drivers") else { return }
        let w = NSWindow(contentViewController: NSHostingController(rootView: DriversView()))
        w.title = L("ThinkBook Drivers")
        w.isReleasedWhenClosed = false
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        driversWindow = w
    }

    private func snapshot<V: View>(_ root: V, size: NSSize, to path: String) {
        let view = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: size.width, height: size.height),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = view
        w.setContentSize(view.fittingSize.height > 0 ? NSSize(width: size.width, height: min(size.height, view.fittingSize.height)) : size)
        w.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }
}

@main
struct ThinkBookToolboxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = ToolboxModel()

    var body: some Scene {
        MenuBarExtra {
            ToolboxView()
                .environmentObject(model)
        } label: {
            // Spoken label: the app's name plus the current power mode, not the symbol's name.
            Image(systemName: model.state.performanceMode?.symbol ?? "laptopcomputer")
                .accessibilityLabel(model.state.performanceMode.map { "ThinkBook Toolbox, " + $0.title }
                                    ?? "ThinkBook Toolbox")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(model)
        }

        Window("ThinkBook Drivers", id: "drivers") {
            DriversView()
        }
        .windowResizability(.contentSize)
    }
}

struct ToolboxView: View {
    @EnvironmentObject var model: ToolboxModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if let err = model.driverError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            batterySection
            performanceSection
            soundSection
            keyboardSection

            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            footer
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { model.refresh() }
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Text("ThinkBook Toolbox").font(.headline)
            Spacer()
            // App version; click to check for updates. (A missing driver is already shown as an
            // orange warning below the header.)
            // Highlighted when an update is waiting; click to open the Software Update dialog.
            Button { model.checkForUpdates(userInitiated: true) } label: {
                HStack(spacing: 3) {
                    if model.update != nil {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("Update available").font(.caption.weight(.semibold))
                    } else {
                        Text(verbatim: "v" + Updater.currentVersion).font(.caption.monospacedDigit())
                    }
                }
                .foregroundStyle(model.update != nil ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help(model.update.map { L("Version %@ is available", $0.version) } ?? L("Check for updates"))
        }
    }


    private var batterySection: some View {
        card {
            if let b = model.battery {
                HStack(spacing: 16) {
                    stat("Charge", b.percent.map { "\($0)%" })
                    stat("Health", b.healthPercent.map { "\($0)%" })
                    stat("Cycles", b.cycleCount.map(String.init))
                    stat("Temp", b.temperatureC.map { String(format: "%.0f°C", $0) })
                }
                if let w = b.watts, w != 0 {
                    Text(L(w > 0 ? "Charging %.1f W" : "Discharging %.1f W", abs(w)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("No AppleSmartBattery data (install SMCBatteryManager).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            toggle("Conservation mode", "Stops charging at about 80% to extend battery life",
                   model.state.conservationMode, model.setConservation)
            toggle("Rapid charge", "Faster charging; turns conservation mode off",
                   model.state.rapidCharge, model.setRapidCharge)
            toggle("Always-on USB", "Charge devices from USB while the laptop sleeps",
                   model.state.alwaysOnUSB, model.setAlwaysOnUSB)
        } title: { sectionTitle("Battery", "battery.75percent") }
    }

    private var performanceSection: some View {
        card {
            if let current = model.state.performanceMode {
                HStack(spacing: 6) {
                    ForEach(PerformanceMode.allCases) { mode in
                        Button { model.setPerformance(mode) } label: {
                            VStack(spacing: 4) {
                                Image(systemName: mode.symbol)
                                Text(mode.title).font(.caption2).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .modeButtonStyle(selected: mode == current)
                    }
                }
            } else {
                unsupported
            }
            if let s = model.sensors {
                HStack(spacing: 16) {
                    stat("CPU", "\(s.cpuTempC)°C")
                    stat("GPU", s.gpuTempC > 0 ? "\(s.gpuTempC)°C" : nil)
                    stat("Fan 1", rpm(s.fan1RPM))
                    stat("Fan 2", rpm(s.fan2RPM))
                }
                .padding(.top, 2)
            }
        } title: { sectionTitle("Power mode", "gauge.with.dots.needle.67percent") }
    }

    private var soundSection: some View {
        card {
            toggle("Speaker tuning", model.speakerOutputIsBuiltIn
                        ? "Lenovo's Dolby speaker EQ, boost and bass protection"
                        : "Only for the built-in speakers. Switch the output back to use it.",
                   model.speakerTuning, { model.speakerTuning = $0 })
                .disabled(!model.speakerOutputIsBuiltIn)
            if model.speakerTuning && model.speakerOutputIsBuiltIn {
                HStack(spacing: 6) {
                    ForEach(SpeakerProfile.allCases) { p in
                        Button { model.speakerProfile = p } label: {
                            VStack(spacing: 4) {
                                Image(systemName: p.symbol)
                                Text(p.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
                            }
                            .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .modeButtonStyle(selected: p == model.speakerProfile)
                    }
                }
                if let c = model.dynamicContent, model.speakerProfile == .dynamic {
                    Label(L("Dynamic hears: %@ — adjusting dialogue, leveler and EQ", L(c.kind.rawValue)),
                          systemImage: "waveform.badge.magnifyingglass")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(model.speakerStatus.text)
                    .font(.caption)
                    .foregroundStyle(statusColor(model.speakerStatus))
                    .fixedSize(horizontal: false, vertical: true)
                if model.speakerStatus == .needsPermission {
                    HStack {
                        Button("Ask Again", action: model.askSpeakerPermissionAgain)
                        Button("Open Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                        }
                    }
                }
            }
        } title: { sectionTitle("Sound", "hifispeaker.2") }
    }

    private func statusColor(_ s: SpeakerEQStatus) -> Color {
        switch s {
        case .running: return .secondary
        case .waiting, .off: return .secondary
        case .failed, .unsupported, .needsPermission: return .orange
        }
    }

    private var keyboardSection: some View {
        card {
            toggle("Fn lock", "Use F1–F12 without holding Fn", model.state.fnLock, model.setFnLock)
            if let level = model.state.keyboardBacklight, !model.state.keyboardBacklightLevels.isEmpty {
                Picker("Backlight", selection: Binding(get: { level }, set: model.setBacklight)) {
                    ForEach(model.state.keyboardBacklightLevels) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        } title: { sectionTitle("Keyboard", "keyboard") }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SettingsButton()
                Button("Drivers…") {
                    // Close the menu bar panel first so it doesn't sit on top of the Drivers window.
                    // (`dismiss` does not close a MenuBarExtra panel; closing its window does, and
                    // clicking the menu bar icon opens it again as usual.)
                    NSApp.windows.first { $0.className.contains("MenuBarExtra") }?.close()
                    openWindow(id: "drivers")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("Refresh") { model.refresh() }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .font(.callout)
    }

    // MARK: Helpers

    private func card<Content: View, Title: View>(@ViewBuilder _ content: () -> Content,
                                                 @ViewBuilder title: () -> Title) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            title()
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var unsupported: some View {
        Text("Not available").font(.caption).foregroundStyle(.secondary)
    }

    private func sectionTitle(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
    }

    private func rpm(_ v: Int) -> String {
        v == 0 ? L("Off") : v.formatted(.number.grouping(.automatic)) + " rpm"
    }

    private func stat(_ title: LocalizedStringKey, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value ?? "—").font(.system(.body, design: .rounded).weight(.semibold))
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func toggle(_ title: LocalizedStringKey, _ help: LocalizedStringKey, _ value: Bool?, _ set: @escaping (Bool) -> Void) -> some View {
        if let v = value {
            Toggle(isOn: Binding(get: { v }, set: set)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(help).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
        }
    }
}

// MARK: - Mode buttons

extension View {
    /// Selected mode: filled (prominent) button, not just a tint, and announced as selected.
    @ViewBuilder
    func modeButtonStyle(selected: Bool) -> some View {
        Group {
            if selected { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Settings

/// Closes the menu bar panel and opens the Settings window (⌘,).
struct SettingsButton: View {
    var body: some View {
        if #available(macOS 14, *) {
            ModernSettingsButton()
        } else {
            Button("Settings…") {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                closeMenuBarPanel()
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}

@available(macOS 14, *)
private struct ModernSettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button("Settings…") {
            openSettings()
            closeMenuBarPanel()
            NSApp.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}

/// `dismiss` doesn't close a MenuBarExtra panel; closing its window does.
@MainActor
func closeMenuBarPanel() {
    NSApp.windows.first { $0.className.contains("MenuBarExtra") }?.close()
}

/// App options that are set once: kept out of the menu bar panel.
struct SettingsView: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
                Toggle("Re-apply power mode at launch", isOn: $model.reapplyPerformanceAtLaunch)
            }
            Section("Keyboard") {
                if model.muteLightsAvailable {
                    row("Mute keys & lights", "F1/F4 mute speakers/mic; their lights follow macOS",
                        Binding(get: { model.syncMuteKeys }, set: { model.syncMuteKeys = $0 }))
                }
                row("Screenshot keys", "F10 copies an area (takes over ⌘⇧S); PrtSc opens the screenshot toolbar",
                    Binding(get: { model.screenshotKeys }, set: model.setScreenshotKeys))
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: LocalizedStringKey, _ help: LocalizedStringKey, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(help).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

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
        if let i = args.firstIndex(of: "--snapshot-settings"), i + 1 < args.count {
            snapshot(SettingsView().environmentObject(ToolboxModel()), size: NSSize(width: 460, height: 420), to: args[i + 1]); return
        }
        if let i = args.firstIndex(of: "--snapshot-menu"), i + 1 < args.count {
            snapshot(ToolboxView().environmentObject(ToolboxModel()), size: NSSize(width: 340, height: 900), to: args[i + 1]); return
        }
        // Debug: `--demo-hud` shows the hotkey popup for 8 s and quits. `-hudGlass regular|clear`
        // and `-hudAppearance dark|light|auto` (defaults args) try other looks.
        if args.contains("--demo-hud") {
            var c = HUDContent.backlight(.high, levels: [.off, .low, .high, .auto])
            if let i = args.firstIndex(of: "--demo-hud"), i + 1 < args.count, !args[i + 1].hasPrefix("-") { c.title = args[i + 1] }
            let secs = UserDefaults.standard.double(forKey: "hudSeconds") > 0 ? UserDefaults.standard.double(forKey: "hudSeconds") : 8
            HUD.shared.show(c, seconds: secs)
            DispatchQueue.main.asyncAfter(deadline: .now() + secs + 0.5) { NSApp.terminate(nil) }
            return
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

        Window("ThinkBook Drivers", id: "drivers") {
            DriversView()
        }
        .windowResizability(.contentSize)

        // ⌘, / "Settings…": general and rarely changed options (Apple HIG, "Settings").
        Settings {
            SettingsView().environmentObject(model)
        }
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
        // The panel's shape, so the cards inside get concentric corners (16 pt padding → 10 pt cards).
        .containerShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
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
            // A waiting update is a status worth colour: a tinted glass chip that opens the Software
            // Update dialog. Otherwise just the version, as plain text (checking by hand is
            // "Check for Updates…" in Settings).
            if let u = model.update {
                Button { model.checkForUpdates(userInitiated: true) } label: {
                    Label("Update available", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .glassChip(tint: .accentColor)
                }
                .buttonStyle(.plain)
                .help(L("Version %@ is available", u.version))
            } else {
                Text(verbatim: "v" + Updater.currentVersion)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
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
                   model.state.conservationMode, model.setConservation, note: "Stops charging at about 80%")
            toggle("Rapid charge", "Faster charging; turns conservation mode off",
                   model.state.rapidCharge, model.setRapidCharge, note: "Turns conservation mode off")
        } title: { sectionTitle("Battery", "battery.75percent") }
    }

    private var performanceSection: some View {
        card {
            if let current = model.state.performanceMode {
                ModeButtonRow(items: PerformanceMode.allCases, selected: current,
                              symbol: { $0.symbol }, title: { $0.title }, minHeight: 44) { model.setPerformance($0) }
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
            toggle("Speaker tuning", "Lenovo's Dolby speaker EQ, boost and bass protection",
                   model.speakerTuning, { model.speakerTuning = $0 },
                   note: model.speakerOutputIsBuiltIn ? nil : "Built-in speakers only")
                .disabled(!model.speakerOutputIsBuiltIn)
            if model.speakerTuning && model.speakerOutputIsBuiltIn {
                ModeButtonRow(items: SpeakerProfile.allCases, selected: model.speakerProfile,
                              symbol: { $0.symbol }, title: { $0.title }) { model.speakerProfile = $0 }
                if let c = model.dynamicContent, model.speakerProfile == .dynamic {
                    Label(L("Detected: %@", L(c.kind.rawValue)), systemImage: "waveform.badge.magnifyingglass")
                        .font(.caption).foregroundStyle(.secondary)
                }
                // Only problems are shown; a running tuning needs no status line.
                if !model.speakerStatus.isRunning {
                    Text(model.speakerStatus.text)
                        .font(.caption)
                        .foregroundStyle(statusColor(model.speakerStatus))
                        .fixedSize(horizontal: false, vertical: true)
                }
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
            toggle("Fn lock", "Use F1–F12 without holding Fn", model.state.fnLock, model.setFnLock,
                   note: "Use F1–F12 without holding Fn")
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
                // Short labels kept at their natural width so they never truncate.
                Button {
                    // Close the menu bar panel first so it doesn't sit on top of the Drivers window.
                    // (`dismiss` does not close a MenuBarExtra panel; closing its window does, and
                    // clicking the menu bar icon opens it again as usual.)
                    NSApp.windows.first { $0.className.contains("MenuBarExtra") }?.close()
                    openWindow(id: "drivers")
                    NSApp.activate(ignoringOtherApps: true)
                } label: { Text("Drivers").fixedSize() }
                .tileButtonStyle()
                OpenSettingsButton().tileButtonStyle()
                Spacer()
                Button { NSApplication.shared.terminate(nil) } label: { Text("Quit").fixedSize() }
                    .tileButtonStyle()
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
        .contentCard(minRadius: 10)   // content layer: plain fill, not glass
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
    /// A switch with its title and, where it matters (a side effect, why it's unavailable), one
    /// short `note` line. The longer explanation is a tooltip.
    private func toggle(_ title: LocalizedStringKey, _ help: LocalizedStringKey, _ value: Bool?,
                        _ set: @escaping (Bool) -> Void, note: LocalizedStringKey? = nil) -> some View {
        if let v = value {
            Toggle(isOn: Binding(get: { v }, set: set)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .help(Text(help))
        }
    }
}

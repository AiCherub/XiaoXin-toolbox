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
            snapshot(DriversView(), size: NSSize(width: 640, height: 900), to: args[i + 1]); return
        }
        if let i = args.firstIndex(of: "--snapshot-settings"), i + 1 < args.count {
            snapshot(SettingsView().environmentObject(ToolboxModel()), size: NSSize(width: 540, height: 560), to: args[i + 1]); return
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
                .accessibilityLabel(model.state.performanceMode.map { "XiaoXin Toolbox, " + $0.title }
                                    ?? "XiaoXin Toolbox")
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

// The menu bar panel, in QuotaView's Liquid Glass style: a progressive tint over the system
// panel glass; charcoal translucent cards; outlined option tiles with a selection mark; round
// icon buttons in the footer. Dark, light or following macOS (Settings → General).
struct ToolboxView: View {
    @EnvironmentObject var model: ToolboxModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(PanelAppearance.key) private var appearanceRaw = PanelAppearance.auto.rawValue
    private var appearance: PanelAppearance { PanelAppearance(rawValue: appearanceRaw) ?? .auto }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let err = model.driverError {
                PanelCard {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            performanceCard
            soundCard
            keyboardCard
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(14)
        .frame(width: 360)
        .background(PanelGlassBackground(cornerRadius: panelCornerRadius, appearance: appearance))
        .panelAppearance(appearance)
        .onAppear { model.refresh() }
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Text("XiaoXin Toolbox").font(.headline)
            Spacer()
            // A waiting update opens the Software Update dialog; otherwise just the version
            // (checking by hand is "Check for Updates…" in Settings).
            if let u = model.update {
                Button { model.checkForUpdates(userInitiated: true) } label: {
                    Label("Update available", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.85)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help(L("Version %@ is available", u.version))
            } else {
                Text(verbatim: "v" + Updater.currentVersion)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }

    private var performanceCard: some View {
        PanelCard {
            PanelRow(title: "Power mode", symbol: "gauge.with.dots.needle.67percent", color: .orange)
            if let current = model.state.performanceMode {
                ModeButtonRow(items: PerformanceMode.allCases, selected: current,
                              symbol: { $0.symbol }, title: { $0.title }, minHeight: 40) { model.setPerformance($0) }
            } else {
                Text("Not available").foregroundStyle(.secondary)
            }
            // Temperatures and fans together, below the modes.
            if let s = model.sensors, !s.isEmpty {
                PanelDivider()
                if s.hasTemperature {
                    let parts = [
                        s.cpuTempC.map { "CPU \($0)°C" },
                        s.gpuTempC.flatMap { $0 > 0 ? "GPU \($0)°C" : nil }
                    ].compactMap { $0 }
                    PanelRow(title: "Temperature", symbol: "thermometer.medium", color: .red, bold: false) {
                        Text(verbatim: parts.joined(separator: " · "))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if s.hasFans {
                    let fans = [
                        s.fan1RPM.map { "FAN1 \(rpm($0))" },
                        s.fan2RPM.map { "FAN2 \(rpm($0))" }
                    ].compactMap { $0 }
                    PanelRow(title: "Fans", symbol: "fan.fill", color: .teal, bold: false) {
                        Text(verbatim: fans.joined(separator: " · "))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
            }
        }
    }

    private var soundCard: some View {
        PanelCard {
            PanelRow(title: "Speaker tuning",
                     subtitle: model.speakerOutputIsBuiltIn ? nil : "Built-in speakers only",
                     symbol: "hifispeaker.2.fill", color: .pink) {
                Toggle("", isOn: Binding(get: { model.speakerTuning && model.speakerOutputIsBuiltIn },
                                         set: { model.speakerTuning = $0 }))
                    .labelsHidden().toggleStyle(.switch)
                    .disabled(!model.speakerOutputIsBuiltIn)
            }
            .help(Text("Lenovo's Dolby speaker EQ, boost and bass protection"))
            if model.speakerTuning && model.speakerOutputIsBuiltIn {
                ModeButtonRow(items: SpeakerProfile.allCases, selected: model.speakerProfile,
                              symbol: { $0.symbol }, title: { $0.title }) { model.speakerProfile = $0 }
                if let c = model.dynamicContent, model.speakerProfile == .dynamic {
                    Text(L("Detected: %@", L(c.kind.rawValue))).font(.caption).foregroundStyle(.secondary)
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
                    .buttonStyle(PanelPillButtonStyle())
                }
            }
        }
    }

    private func statusColor(_ s: SpeakerEQStatus) -> Color {
        switch s {
        case .running, .waiting, .off: return .secondary
        case .failed, .unsupported, .needsPermission: return .orange
        }
    }

    private var keyboardCard: some View {
        PanelCard {
            if let v = model.state.fnLock {
                PanelRow(title: "Fn lock", subtitle: "Use F1–F12 without holding Fn", symbol: "keyboard.fill", color: .blue) {
                    Toggle("", isOn: Binding(get: { v }, set: model.setFnLock)).labelsHidden().toggleStyle(.switch)
                }
            }
            if let level = model.state.keyboardBacklight, !model.state.keyboardBacklightLevels.isEmpty {
                PanelDivider()
                PanelRow(title: "Backlight", symbol: "light.max", color: .indigo, bold: false) {
                    Picker("", selection: Binding(get: { level }, set: model.setBacklight)) {
                        ForEach(model.state.keyboardBacklightLevels) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
        }
    }

    /// Drivers (with its label) on the left, where it used to be; Settings and Quit as round
    /// icon buttons on the right.
    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                // Close the menu bar panel first so it doesn't sit on top of the Drivers window.
                // (`dismiss` does not close a MenuBarExtra panel; closing its window does, and
                // clicking the menu bar icon opens it again as usual.)
                NSApp.windows.first { $0.className.contains("MenuBarExtra") }?.close()
                openWindow(id: "drivers")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Drivers", systemImage: "wrench.and.screwdriver").fixedSize()
            }
            .buttonStyle(PanelCapsuleButtonStyle())
            Spacer(minLength: 8)
            Group {
                OpenSettingsButton(iconOnly: true)
                Button { NSApplication.shared.terminate(nil) } label: { Image(systemName: "power") }
                    .help(L("Quit"))
                    .accessibilityLabel(Text("Quit"))
            }
            .buttonStyle(PanelCircleButtonStyle())
        }
        .padding(.horizontal, 4)
    }

    private func rpm(_ v: Int) -> String {
        v == 0 ? L("Off") : "\(v) rpm"
    }
}

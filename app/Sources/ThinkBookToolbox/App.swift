import SwiftUI
import ThinkBookKit
import ThinkBookAudio

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        // Debug: `--snapshot-settings <file.png>` / `--snapshot-menu <file.png>` render Settings
        // or the menu bar panel to a PNG and quit (add `-AppleLanguages "(zh-Hans)"` to check
        // a translation). Quit the running app first: the panel's model starts speaker tuning.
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
    }

    func applicationWillTerminate(_ notification: Notification) {
        AudioMute.cleanupOnTerminate()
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
    @AppStorage(PanelAppearance.key) private var appearanceRaw = PanelAppearance.auto.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var expansion = PanelExpansionController()
    @State private var hoveredTempRow = false
    @State private var hoveredFanRow = false
    @State private var hoveredBatteryRow = false
    @State private var hoveredNetworkRow = false
    private var appearance: PanelAppearance { PanelAppearance(rawValue: appearanceRaw) ?? .auto }
    private static let chartTopSpacing: CGFloat = 10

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
            controlsCard
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(14)
        .frame(width: 360, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(PanelGlassBackground(appearance: appearance))
        .background(PanelWindowTopPin(controller: expansion))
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
            // Temperatures, fans, battery power and network throughput together, below the modes.
            // Click any row to expand its history chart.
            let battVoltageMV = model.sensors?.battVoltageMV ?? model.battery?.voltageMV
            let battCurrentMA = model.sensors?.battCurrentMA ?? model.battery?.amperageMA
            let hasBatteryPower = battVoltageMV != nil || battCurrentMA != nil
            let hasTemp = model.sensors?.hasTemperature == true
            let hasFans = model.sensors?.hasFans == true
            if hasTemp || hasFans || hasBatteryPower || model.networkAvailable {
                PanelDivider()
                if let s = model.sensors, s.hasTemperature {
                    let parts = [
                        s.mbTempC.map { "\(L("MB")) \($0)°C" },
                        s.cpuTempC.map { "CPU \($0)°C" },
                        s.gpuTempC.flatMap { $0 > 0 ? "GPU \($0)°C" : nil }
                    ].compactMap { $0 }
                    let hasTempHistory = model.sensorHistory.contains {
                        $0.mbTempC != nil || $0.cpuTempC != nil || $0.gpuTempC != nil
                    }
                    let tempChartHeight = SensorTrendChart.naturalHeight(hasData: hasTempHistory)
                    let tempSlotFullHeight = Self.chartTopSpacing + tempChartHeight
                    let tempProgress = expansion.progress(for: .temperature)

                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            expansion.toggle(.temperature, fullHeight: tempSlotFullHeight, reduceMotion: reduceMotion)
                        } label: {
                            PanelRow(title: "Temperature", symbol: "thermometer.medium", color: .red, bold: false) {
                                HStack(spacing: 5) {
                                    Text(verbatim: parts.joined(separator: " · "))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .rotationEffect(.degrees(180 * tempProgress))
                                }
                                .layoutPriority(1)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(hoveredTempRow ? 0.06 : 0))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, -4)
                        .onHover { hoveredTempRow = $0 }

                        PanelDisclosureSlot(
                            revealedHeight: expansion.renderedHeight(for: .temperature),
                            progress: tempProgress,
                            topSpacing: Self.chartTopSpacing,
                            contentHeight: tempChartHeight
                        ) {
                            SensorTrendChart(
                                series: [
                                    TrendSeries(
                                        label: L("MB"),
                                        color: .green,
                                        values: model.sensorHistory.map { $0.mbTempC.map(Double.init) }
                                    ),
                                    TrendSeries(
                                        label: "CPU",
                                        color: .red,
                                        values: model.sensorHistory.map { $0.cpuTempC.map(Double.init) }
                                    ),
                                    TrendSeries(
                                        label: "GPU",
                                        color: .orange,
                                        values: model.sensorHistory.map { $0.gpuTempC.map(Double.init) }
                                    ),
                                ],
                                sampleSpanSeconds: model.historySpanSeconds,
                                unitSuffix: "°C",
                                minBaseline: 20,
                                stepSize: 10
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: tempSlotFullHeight) { newHeight in
                        expansion.syncFullHeight(.temperature, fullHeight: newHeight, reduceMotion: reduceMotion)
                    }
                }
                if let s = model.sensors, s.hasFans {
                    let fans = [
                        s.fan1RPM.map { "\(L("FAN1")) \(rpm($0))" },
                        s.fan2RPM.map { "\(L("FAN2")) \(rpm($0))" }
                    ].compactMap { $0 }
                    let hasFanHistory = model.sensorHistory.contains {
                        $0.fan1RPM != nil || $0.fan2RPM != nil
                    }
                    let fanChartHeight = SensorTrendChart.naturalHeight(hasData: hasFanHistory)
                    let fanSlotFullHeight = Self.chartTopSpacing + fanChartHeight
                    let fanProgress = expansion.progress(for: .fans)

                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            expansion.toggle(.fans, fullHeight: fanSlotFullHeight, reduceMotion: reduceMotion)
                        } label: {
                            PanelRow(title: "Fans", symbol: "fan.fill", color: .teal, bold: false) {
                                HStack(spacing: 5) {
                                    Text(verbatim: fans.joined(separator: " · "))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .rotationEffect(.degrees(180 * fanProgress))
                                }
                                .layoutPriority(1)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(hoveredFanRow ? 0.06 : 0))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, -4)
                        .onHover { hoveredFanRow = $0 }

                        PanelDisclosureSlot(
                            revealedHeight: expansion.renderedHeight(for: .fans),
                            progress: fanProgress,
                            topSpacing: Self.chartTopSpacing,
                            contentHeight: fanChartHeight
                        ) {
                            SensorTrendChart(
                                series: [
                                    TrendSeries(
                                        label: L("FAN1"),
                                        color: .teal,
                                        values: model.sensorHistory.map { $0.fan1RPM.map(Double.init) }
                                    ),
                                    TrendSeries(
                                        label: L("FAN2"),
                                        color: .blue,
                                        values: model.sensorHistory.map { $0.fan2RPM.map(Double.init) }
                                    ),
                                ],
                                sampleSpanSeconds: model.historySpanSeconds,
                                unitSuffix: "",
                                minBaseline: 0,
                                stepSize: 1000
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: fanSlotFullHeight) { newHeight in
                        expansion.syncFullHeight(.fans, fullHeight: newHeight, reduceMotion: reduceMotion)
                    }
                }
                if hasBatteryPower {
                    let battParts = [
                        battVoltageMV.map { L("Voltage %@", String(format: "%.2f V", Double($0) / 1000.0)) },
                        battCurrentMA.map { L("Current %@", ($0 > 0 ? "+\($0)" : "\($0)") + " mA") }
                    ].compactMap { $0 }
                    let hasBattHistory = model.sensorHistory.contains {
                        $0.battVoltageMV != nil || $0.battCurrentMA != nil
                    }
                    let battChartHeight = SensorTrendChart.naturalHeight(hasData: hasBattHistory)
                    let battSlotFullHeight = Self.chartTopSpacing + battChartHeight
                    let battProgress = expansion.progress(for: .battery)

                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            expansion.toggle(.battery, fullHeight: battSlotFullHeight, reduceMotion: reduceMotion)
                        } label: {
                            PanelRow(title: "Battery", symbol: "battery.100", color: .green, bold: false) {
                                HStack(spacing: 5) {
                                    Text(verbatim: battParts.joined(separator: " · "))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .rotationEffect(.degrees(180 * battProgress))
                                }
                                .layoutPriority(1)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(hoveredBatteryRow ? 0.06 : 0))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, -4)
                        .onHover { hoveredBatteryRow = $0 }

                        PanelDisclosureSlot(
                            revealedHeight: expansion.renderedHeight(for: .battery),
                            progress: battProgress,
                            topSpacing: Self.chartTopSpacing,
                            contentHeight: battChartHeight
                        ) {
                            SensorTrendChart(
                                primarySeries: [
                                    TrendSeries(
                                        label: L("Volt"),
                                        color: .green,
                                        values: model.sensorHistory.map { $0.battVoltageMV.map { Double($0) / 1000.0 } }
                                    ),
                                ],
                                primaryAxis: TrendAxis(unitSuffix: "V", minBaseline: 0, stepSize: 0.5, decimals: 1),
                                secondarySeries: [
                                    TrendSeries(
                                        label: L("Amp"),
                                        color: .orange,
                                        values: model.sensorHistory.map { $0.battCurrentMA.map(Double.init) }
                                    ),
                                ],
                                secondaryAxis: TrendAxis(unitSuffix: "mA", minBaseline: nil, stepSize: 500, decimals: 0, showSign: true),
                                sampleSpanSeconds: model.historySpanSeconds
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: battSlotFullHeight) { newHeight in
                        expansion.syncFullHeight(.battery, fullHeight: newHeight, reduceMotion: reduceMotion)
                    }
                }
                if model.networkAvailable {
                    // Directly under the battery, with no divider in between.
                    let netParts = [
                        L("Upload %@", ByteRate.string(model.network?.upBytesPerSec ?? 0)),
                        L("Download %@", ByteRate.string(model.network?.downBytesPerSec ?? 0))
                    ]
                    let hasNetHistory = !model.networkHistory.isEmpty
                    let netChartHeight = SensorTrendChart.naturalHeight(hasData: hasNetHistory)
                    let netSlotFullHeight = Self.chartTopSpacing + netChartHeight
                    let netProgress = expansion.progress(for: .network)
                    let (netDivisor, netAxis) = ByteRate.axis(
                        peakBytesPerSec: model.networkHistory.reduce(0) { max($0, $1.upBytesPerSec, $1.downBytesPerSec) }
                    )

                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            expansion.toggle(.network, fullHeight: netSlotFullHeight, reduceMotion: reduceMotion)
                        } label: {
                            PanelRow(title: "Network", symbol: "network", color: .blue, bold: false) {
                                HStack(spacing: 5) {
                                    Text(verbatim: netParts.joined(separator: " · "))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .rotationEffect(.degrees(180 * netProgress))
                                }
                                .layoutPriority(1)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(hoveredNetworkRow ? 0.06 : 0))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, -4)
                        .onHover { hoveredNetworkRow = $0 }

                        PanelDisclosureSlot(
                            revealedHeight: expansion.renderedHeight(for: .network),
                            progress: netProgress,
                            topSpacing: Self.chartTopSpacing,
                            contentHeight: netChartHeight
                        ) {
                            SensorTrendChart(
                                series: [
                                    TrendSeries(
                                        label: L("Upload"),
                                        color: .orange,
                                        values: model.networkHistory.map { $0.upBytesPerSec / netDivisor }
                                    ),
                                    TrendSeries(
                                        label: L("Download"),
                                        color: .blue,
                                        values: model.networkHistory.map { $0.downBytesPerSec / netDivisor }
                                    ),
                                ],
                                sampleSpanSeconds: model.networkHistorySpanSeconds,
                                axis: netAxis
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: netSlotFullHeight) { newHeight in
                        expansion.syncFullHeight(.network, fullHeight: newHeight, reduceMotion: reduceMotion)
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

    @ViewBuilder
    private var controlsCard: some View {
        if model.state.rapidCharge != nil || model.state.conservationMode != nil || model.state.fnLock != nil {
            PanelCard {
                if let v = model.state.rapidCharge {
                    PanelRow(title: "Rapid charge", subtitle: "Charges at a higher current",
                             symbol: "bolt.fill", color: .orange) {
                        Toggle("", isOn: Binding(get: { v }, set: model.setRapidCharge))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    .help(Text("Faster charging; turns conservation mode off"))
                }
                if let v = model.state.conservationMode {
                    PanelRow(title: "Conservation mode", subtitle: "Stops charging at about 60%",
                             symbol: "battery.50", color: .green) {
                        Toggle("", isOn: Binding(get: { v }, set: model.setConservation))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    .help(Text("Stops charging at about 60% to extend battery life"))
                }
                if let v = model.state.fnLock {
                    PanelRow(title: "Fn lock", subtitle: "Use F1–F12 without holding Fn", symbol: "keyboard.fill", color: .blue) {
                        Toggle("", isOn: Binding(get: { v }, set: model.setFnLock)).labelsHidden().toggleStyle(.switch)
                    }
                }
            }
        }
    }

    /// Settings and Quit as round icon buttons on the right.
    private var footer: some View {
        HStack(spacing: 8) {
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

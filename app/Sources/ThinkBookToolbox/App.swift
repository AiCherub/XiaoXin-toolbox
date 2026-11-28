import SwiftUI
import ThinkBookKit

@main
struct ThinkBookToolboxApp: App {
    @StateObject private var model = ToolboxModel()

    var body: some Scene {
        MenuBarExtra {
            ToolboxView()
                .environmentObject(model)
        } label: {
            Image(systemName: model.state.performanceMode?.symbol ?? "laptopcomputer")
        }
        .menuBarExtraStyle(.window)
    }
}

struct ToolboxView: View {
    @EnvironmentObject var model: ToolboxModel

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
            Image(systemName: "laptopcomputer").font(.title2)
            VStack(alignment: .leading) {
                Text("ThinkBook Toolbox").font(.headline)
                Text(model.machine.model).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Circle().fill(model.isConnected ? .green : .orange).frame(width: 8, height: 8)
                .help(model.isConnected ? "Driver connected" : "Driver not connected")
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
                    Text(String(format: "%@ %.1f W", w > 0 ? "Charging" : "Discharging", abs(w)))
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
                        .buttonStyle(.bordered)
                        .tint(mode == current ? Color.accentColor : nil)
                    }
                }
            } else {
                unsupported
            }
        } title: { sectionTitle("Power mode", "gauge.with.dots.needle.67percent") }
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
            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
            Toggle("Re-apply power mode at launch", isOn: $model.reapplyPerformanceAtLaunch)
            HStack {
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

    private func sectionTitle(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
    }

    private func stat(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value ?? "—").font(.system(.body, design: .rounded).weight(.semibold))
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func toggle(_ title: String, _ help: String, _ value: Bool?, _ set: @escaping (Bool) -> Void) -> some View {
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

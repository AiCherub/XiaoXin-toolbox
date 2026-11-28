import Foundation
import ServiceManagement
import ThinkBookKit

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

    init() {
        reapplyPerformanceAtLaunch = UserDefaults.standard.bool(forKey: "reapplyPerformance")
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
    }

    var isConnected: Bool { device != nil }

    func connect() {
        do {
            device = try ThinkBook()
            driverError = nil
        } catch {
            device = nil
            driverError = "\(error)"
        }
    }

    func refresh() {
        if device == nil { connect() }
        battery = BatteryInfo.read()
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

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = "Launch at login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

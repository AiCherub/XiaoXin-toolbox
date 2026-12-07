import Foundation
import AppKit
import ApplicationServices
import CoreWLAN
import Darwin

/// System-level actions triggered by ThinkBook Toolbox shortcuts:
/// Open System Settings, Lock Screen, Control Center Screen Mirroring, and Airplane Mode.
public enum SystemActions {

    // MARK: - Accessibility

    public static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAccessibilityPermission() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Open System Settings

    public static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:") {
            NSWorkspace.shared.open(url)
        } else {
            let appURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")
            NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
        }
    }

    // MARK: - Lock Screen

    private typealias LockScreenFn = @convention(c) () -> Void
    private static let sacLockScreenImmediate: LockScreenFn? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let sym = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(sym, to: LockScreenFn.self)
    }()

    /// Locks macOS immediately (same mechanism as ⌃⌘Q), falling back to CGSession if unavailable.
    public static func lockScreen() {
        if let lock = sacLockScreenImmediate {
            lock()
            return
        }
        let cgSession = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
        if FileManager.default.isExecutableFile(atPath: cgSession) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cgSession)
            p.arguments = ["-suspend"]
            try? p.run()
        }
    }

    // MARK: - Control Center Screen Mirroring

    /// Opens (or toggles) macOS Control Center's "Screen Mirroring" popover.
    /// Returns `false` if Accessibility permission is not yet granted.
    @discardableResult
    public static func openControlCenterScreenMirroring() -> Bool {
        guard AXIsProcessTrusted() else {
            _ = requestAccessibilityPermission()
            return false
        }
        guard let ccApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else {
            return false
        }
        let axApp = AXUIElementCreateApplication(ccApp.processIdentifier)
        let menuItems = controlCenterMenuBarItems(axApp)

        // 1. If the standalone Screen Mirroring icon is shown in the menu bar, pressing it directly
        // toggles the exact standalone Screen Mirroring popover.
        if let standalone = menuItems.first(where: { isScreenMirroringMenuExtra($0) }) {
            AXUIElementPerformAction(standalone, kAXPressAction as CFString)
            return true
        }

        let ccButton = menuItems.first(where: { isControlCenterMenuExtra($0) }) ?? menuItems.first

        // 2. If Control Center is already open, either close it (if already showing Screen Mirroring)
        // or immediately press the Screen Mirroring tile.
        let windows = axWindows(of: axApp)
        if !windows.isEmpty {
            if windows.contains(where: { findElement(in: $0, matching: isScreenMirroringExpandedView) != nil }) {
                if let ccButton { AXUIElementPerformAction(ccButton, kAXPressAction as CFString) }
                return true
            }
            for win in windows {
                if let tile = findElement(in: win, matching: isScreenMirroringTile), pressElement(tile) {
                    return true
                }
            }
        }

        // 3. Open Control Center, then click the Screen Mirroring tile as soon as the window appears.
        guard let ccButton else { return false }
        AXUIElementPerformAction(ccButton, kAXPressAction as CFString)
        clickScreenMirroringTileWhenReady(axApp: axApp, remainingAttempts: 16)
        return true
    }

    private static func clickScreenMirroringTileWhenReady(axApp: AXUIElement, remainingAttempts: Int) {
        guard remainingAttempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            for win in axWindows(of: axApp) {
                if let tile = findElement(in: win, matching: isScreenMirroringTile), pressElement(tile) {
                    return
                }
            }
            clickScreenMirroringTileWhenReady(axApp: axApp, remainingAttempts: remainingAttempts - 1)
        }
    }

    @discardableResult
    private static func pressElement(_ el: AXUIElement, depth: Int = 0) -> Bool {
        if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
            return true
        }
        guard depth < 3 else { return false }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return false }
        for child in children {
            if pressElement(child, depth: depth + 1) { return true }
        }
        return false
    }

    private static func controlCenterMenuBarItems(_ axApp: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        for attr in [kAXExtrasMenuBarAttribute, kAXMenuBarAttribute] {
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, attr as CFString, &barRef) == .success,
                  let barRef, CFGetTypeID(barRef) == AXUIElementGetTypeID() else { continue }
            let bar = barRef as! AXUIElement
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let items = childrenRef as? [AXUIElement] {
                result.append(contentsOf: items)
            }
        }
        return result
    }

    private static func axWindows(of axApp: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
            result.append(focusedRef as! AXUIElement)
        }
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let wins = windowsRef as? [AXUIElement] {
            result.append(contentsOf: wins)
        }
        return result
    }

    private static func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func isScreenMirroringMenuExtra(_ el: AXUIElement) -> Bool {
        if let id = axString(el, kAXIdentifierAttribute),
           id.localizedCaseInsensitiveContains("screen-mirroring") || id.localizedCaseInsensitiveContains("screenmirroring") {
            return true
        }
        for attr in [kAXDescriptionAttribute, kAXTitleAttribute] {
            if let s = axString(el, attr), matchesScreenMirroringText(s) { return true }
        }
        return false
    }

    private static func isControlCenterMenuExtra(_ el: AXUIElement) -> Bool {
        if let id = axString(el, kAXIdentifierAttribute),
           id.localizedCaseInsensitiveContains("controlcenter") || id.localizedCaseInsensitiveContains("bentobox") {
            return true
        }
        for attr in [kAXDescriptionAttribute, kAXTitleAttribute] {
            if let s = axString(el, attr) {
                let low = s.lowercased()
                if s.contains("控制中心") || low.contains("control center") || low.contains("control centre") {
                    return true
                }
            }
        }
        return false
    }

    private static func isScreenMirroringTile(_ el: AXUIElement) -> Bool {
        if let id = axString(el, kAXIdentifierAttribute) {
            if id == "controlcenter-screen-mirroring" || id.localizedCaseInsensitiveContains("controlcenter-screen-mirroring") {
                return true
            }
        }
        let role = axString(el, kAXRoleAttribute) ?? ""
        guard role == (kAXButtonRole as String) || role == (kAXCheckBoxRole as String) else { return false }
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let s = axString(el, attr), matchesScreenMirroringText(s) { return true }
        }
        return false
    }

    private static func isScreenMirroringExpandedView(_ el: AXUIElement) -> Bool {
        if let id = axString(el, kAXIdentifierAttribute),
           id == "screen-mirroring-header" || id == "screen-mirroring-device-list" {
            return true
        }
        return false
    }

    private static func matchesScreenMirroringText(_ s: String) -> Bool {
        let low = s.lowercased()
        return s.contains("屏幕镜像") || s.contains("螢幕鏡像") || low.contains("screen mirroring")
    }

    private static func findElement(in root: AXUIElement, depth: Int = 0, matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        guard depth <= 12 else { return nil }
        if predicate(root) { return root }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }
        for child in children {
            if let found = findElement(in: child, depth: depth + 1, matching: predicate) {
                return found
            }
        }
        return nil
    }
}

/// Manages Airplane Mode by toggling Wi-Fi and Bluetooth together and restoring their prior states.
public final class AirplaneModeController {
    private static let savedWiFiKey = "airplaneMode.savedWiFi"
    private static let savedBTKey = "airplaneMode.savedBluetooth"
    private static let activeKey = "airplaneMode.active"

    private let queue = DispatchQueue(label: "local.thinkbook.airplane", qos: .userInitiated)
    private let lock = NSLock()

    private var cachedWiFiOn: Bool?
    private var cachedBTOn: Bool?
    private var cachedActive: Bool

    private typealias BTGetFn = @convention(c) () -> Int32
    private typealias BTSetFn = @convention(c) (Int32) -> Void
    private let btGet: BTGetFn?
    private let btSet: BTSetFn?

    public init() {
        if let handle = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY) {
            btGet = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState").map { unsafeBitCast($0, to: BTGetFn.self) }
            btSet = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState").map { unsafeBitCast($0, to: BTSetFn.self) }
        } else {
            btGet = nil
            btSet = nil
        }
        cachedActive = UserDefaults.standard.bool(forKey: Self.activeKey)
        refreshStateAsync()
    }

    public var isOn: Bool {
        lock.lock(); defer { lock.unlock() }
        return cachedActive
    }

    /// Reads actual Wi-Fi / Bluetooth hardware power states in the background.
    public func refreshStateAsync(completion: ((Bool) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            let wifi = self.readWiFiPower()
            let bt = self.readBluetoothPower()
            self.lock.lock()
            self.cachedWiFiOn = wifi
            self.cachedBTOn = bt
            // If either radio is currently on, Airplane Mode is definitely off.
            if wifi == true || bt == true {
                self.cachedActive = false
            } else if wifi == false && (bt == false || bt == nil) {
                self.cachedActive = true
            }
            let active = self.cachedActive
            self.lock.unlock()
            UserDefaults.standard.set(active, forKey: Self.activeKey)
            if let completion {
                DispatchQueue.main.async { completion(active) }
            }
        }
    }

    /// Immediately computes the next Airplane Mode state (for instant HUD feedback),
    /// then applies Wi-Fi + Bluetooth power changes asynchronously on a serial queue.
    @discardableResult
    public func toggle(completion: ((Bool) -> Void)? = nil) -> Bool {
        // Quick Wi-Fi check is fast; Bluetooth uses cached value to keep the UI instant.
        let quickWiFi = readWiFiPower()
        lock.lock()
        if let quickWiFi { cachedWiFiOn = quickWiFi }
        let currentlyAnyOn = (cachedWiFiOn == true) || (cachedBTOn == true)
        let targetAirplaneOn: Bool
        if currentlyAnyOn {
            targetAirplaneOn = true
        } else {
            targetAirplaneOn = !cachedActive
        }
        cachedActive = targetAirplaneOn
        lock.unlock()
        UserDefaults.standard.set(targetAirplaneOn, forKey: Self.activeKey)

        queue.async { [weak self] in
            guard let self else { return }
            if targetAirplaneOn {
                let wifiWasOn = self.readWiFiPower() ?? true
                let btWasOn = self.readBluetoothPower() ?? true
                UserDefaults.standard.set(wifiWasOn, forKey: Self.savedWiFiKey)
                UserDefaults.standard.set(btWasOn, forKey: Self.savedBTKey)
                self.setWiFiPower(false)
                self.setBluetoothPower(false)
                self.lock.lock()
                self.cachedWiFiOn = false
                self.cachedBTOn = false
                self.cachedActive = true
                self.lock.unlock()
            } else {
                let ud = UserDefaults.standard
                var restoreWiFi = ud.object(forKey: Self.savedWiFiKey) as? Bool ?? true
                var restoreBT = ud.object(forKey: Self.savedBTKey) as? Bool ?? true
                // If both saved values were false, turn both on so exiting Airplane Mode is meaningful.
                if !restoreWiFi && !restoreBT { restoreWiFi = true; restoreBT = true }
                if restoreWiFi { self.setWiFiPower(true) }
                if restoreBT { self.setBluetoothPower(true) }
                self.lock.lock()
                self.cachedWiFiOn = restoreWiFi
                self.cachedBTOn = restoreBT
                self.cachedActive = false
                self.lock.unlock()
            }
            UserDefaults.standard.set(targetAirplaneOn, forKey: Self.activeKey)
            if let completion {
                DispatchQueue.main.async { completion(targetAirplaneOn) }
            }
        }
        return targetAirplaneOn
    }

    // MARK: - Wi-Fi

    private func readWiFiPower() -> Bool? {
        CWWiFiClient.shared().interface()?.powerOn()
    }

    private func setWiFiPower(_ on: Bool) {
        if let iface = CWWiFiClient.shared().interface() {
            do {
                try iface.setPower(on)
                return
            } catch {
                // Fall through to networksetup if CoreWLAN fails.
            }
        }
        let dev = CWWiFiClient.shared().interface()?.interfaceName ?? detectWiFiDevice() ?? "en0"
        _ = try? Shell.run("/usr/sbin/networksetup", ["-setairportpower", dev, on ? "on" : "off"])
    }

    private func detectWiFiDevice() -> String? {
        guard let out = try? Shell.run("/usr/sbin/networksetup", ["-listallhardwareports"]) else { return nil }
        let lines = out.components(separatedBy: .newlines)
        for i in lines.indices where lines[i].contains("Hardware Port: Wi-Fi") || lines[i].contains("Hardware Port: AirPort") {
            if i + 1 < lines.count, let range = lines[i + 1].range(of: "Device: ") {
                return String(lines[i + 1][range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // MARK: - Bluetooth

    private func readBluetoothPower() -> Bool? {
        guard let btGet else { return nil }
        let v = btGet()
        guard v == 0 || v == 1 else { return nil }
        return v == 1
    }

    private func setBluetoothPower(_ on: Bool) {
        btSet?(on ? 1 : 0)
    }
}

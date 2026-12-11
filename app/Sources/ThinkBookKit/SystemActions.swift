import Foundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreWLAN
import Darwin

/// System-level actions triggered by ThinkBook Toolbox shortcuts:
/// Open System Settings, Lock Screen, Control Center Screen Mirroring, Refresh (⌘R), and Airplane Mode.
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

    // MARK: - Refresh (⌘R)

    /// Sends a synthetic ⌘R key press to the frontmost app (same as pressing Command + R).
    /// Returns `false` if Accessibility permission is not yet granted.
    @discardableResult
    public static func sendCommandR() -> Bool {
        guard AXIsProcessTrusted() else {
            _ = requestAccessibilityPermission()
            return false
        }
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(kVK_ANSI_R)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Control Center Screen Mirroring

    private static let sequenceLock = NSLock()
    private static var openSequenceToken: UInt64 = 0

    private static func nextSequenceToken() -> UInt64 {
        sequenceLock.lock(); defer { sequenceLock.unlock() }
        openSequenceToken &+= 1
        return openSequenceToken
    }

    private static func isCurrentSequenceToken(_ token: UInt64) -> Bool {
        sequenceLock.lock(); defer { sequenceLock.unlock() }
        return openSequenceToken == token
    }

    private struct ControlCenterStrings {
        let showDetails: Set<String>
        let hideDetails: Set<String>
        let screenMirroring: Set<String>
        let controlCenter: Set<String>

        static let shared: ControlCenterStrings = {
            let bundle = Bundle(path: "/System/Library/CoreServices/ControlCenter.app")

            func normalized(_ s: String?) -> String? {
                guard let s else { return nil }
                let collapsed = s
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                    .lowercased()
                return collapsed.isEmpty ? nil : collapsed
            }

            func localized(_ key: String, table: String? = nil) -> String? {
                guard let bundle else { return nil }
                let value = bundle.localizedString(forKey: key, value: nil, table: table)
                return normalized(value)
            }

            var show: Set<String> = ["show details", "显示详细信息", "顯示詳細資訊"]
            if let s = localized("show details") { show.insert(s) }

            var hide: Set<String> = ["hide details", "隐藏详细信息", "隱藏詳細資訊"]
            if let s = localized("hide details") { hide.insert(s) }

            var sm: Set<String> = ["screen mirroring", "屏幕镜像", "螢幕鏡像"]
            if let s = localized("Screen Mirroring", table: "ScreenMirroring") { sm.insert(s) }
            if let s = localized("Screen\nMirroring", table: "ScreenMirroring") { sm.insert(s) }

            var cc: Set<String> = ["control center", "control centre", "控制中心"]
            if let s = localized("Control Center") { cc.insert(s) }

            return ControlCenterStrings(
                showDetails: show,
                hideDetails: hide,
                screenMirroring: sm,
                controlCenter: cc
            )
        }()
    }

    private enum TileActionStrategy {
        case customShowDetails
        case standardAction
    }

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
        let token = nextSequenceToken()
        let axApp = AXUIElementCreateApplication(ccApp.processIdentifier)
        let menuItems = controlCenterMenuBarItems(axApp)

        // 1. If the standalone Screen Mirroring icon is shown in the menu bar, pressing it directly
        // toggles the exact standalone Screen Mirroring popover without flashing Control Center.
        if let standalone = menuItems.first(where: { isScreenMirroringMenuExtra($0) }) {
            AXUIElementPerformAction(standalone, kAXPressAction as CFString)
            return true
        }

        let ccButton = menuItems.first(where: { isControlCenterMenuExtra($0) }) ?? menuItems.first

        // 2. If Control Center is already open, either close it (if already showing Screen Mirroring)
        // or immediately expand the Screen Mirroring tile.
        let windows = axWindows(of: axApp)
        if !windows.isEmpty {
            if isScreenMirroringExpanded(in: windows) {
                if let ccButton { AXUIElementPerformAction(ccButton, kAXPressAction as CFString) }
                return true
            }
            if let tile = findScreenMirroringTile(in: windows) {
                attemptInitialExpansion(tile: tile, axApp: axApp, token: token)
                return true
            }
        }

        // 3. Open Control Center, wait for the Screen Mirroring tile to appear, then expand it and verify.
        guard let ccButton else { return false }
        AXUIElementPerformAction(ccButton, kAXPressAction as CFString)
        pollAndExpandScreenMirroring(axApp: axApp, token: token, remainingPolls: 25)
        return true
    }

    private static func attemptInitialExpansion(tile: AXUIElement, axApp: AXUIElement, token: UInt64) {
        let didCustom = triggerScreenMirroringTile(tile, strategy: .customShowDetails)
        if !didCustom {
            _ = triggerScreenMirroringTile(tile, strategy: .standardAction)
        }
        verifyAndRetryExpansion(
            axApp: axApp,
            token: token,
            remainingRetries: 2,
            preferCustom: didCustom
        )
    }

    private static func pollAndExpandScreenMirroring(axApp: AXUIElement, token: UInt64, remainingPolls: Int) {
        guard remainingPolls > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            guard isCurrentSequenceToken(token) else { return }
            let windows = axWindows(of: axApp)
            if isScreenMirroringExpanded(in: windows) {
                return
            }
            if let tile = findScreenMirroringTile(in: windows) {
                attemptInitialExpansion(tile: tile, axApp: axApp, token: token)
                return
            }
            pollAndExpandScreenMirroring(axApp: axApp, token: token, remainingPolls: remainingPolls - 1)
        }
    }

    /// Verifies that Control Center actually transitioned to the expanded Screen Mirroring view.
    /// If the tile is still visible on the main grid (e.g. first action fired mid-open-animation, or
    /// one action type was a no-op on a different macOS release), retries cleanly without double-toggling.
    private static func verifyAndRetryExpansion(
        axApp: AXUIElement,
        token: UInt64,
        remainingRetries: Int,
        preferCustom: Bool
    ) {
        guard remainingRetries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard isCurrentSequenceToken(token) else { return }
            let windows = axWindows(of: axApp)
            if isScreenMirroringExpanded(in: windows) {
                return
            }
            guard let tile = findScreenMirroringTile(in: windows) else {
                return
            }
            // Retry the primary strategy once (handles open-animation drop), then fall back to the other.
            let strategy: TileActionStrategy = (remainingRetries > 1)
                ? (preferCustom ? .customShowDetails : .standardAction)
                : (preferCustom ? .standardAction : .customShowDetails)
            if !triggerScreenMirroringTile(tile, strategy: strategy) {
                let fallback: TileActionStrategy = (strategy == .customShowDetails) ? .standardAction : .customShowDetails
                _ = triggerScreenMirroringTile(tile, strategy: fallback)
            }
            verifyAndRetryExpansion(
                axApp: axApp,
                token: token,
                remainingRetries: remainingRetries - 1,
                preferCustom: preferCustom
            )
        }
    }

    @discardableResult
    private static func triggerScreenMirroringTile(_ tile: AXUIElement, strategy: TileActionStrategy) -> Bool {
        switch strategy {
        case .customShowDetails:
            // Control Center's SwiftUI BentoBox tiles expose their expand handler as a localized
            // custom Accessibility action ("show details" / "显示详细信息") rather than AXPress.
            let candidates = actionCandidates(for: tile, includeSingleTileParents: true)
            // Pass 1: Explicit localized "show details" custom action.
            for el in candidates {
                for action in axActionNames(el) where isShowDetailsAction(action) {
                    if AXUIElementPerformAction(el, action as CFString) == .success {
                        return true
                    }
                }
            }
            // Pass 2: Any other custom SwiftUI action ("Name:...") except "hide details".
            for el in candidates {
                for action in axActionNames(el) where isOtherCustomExpandAction(action) {
                    if AXUIElementPerformAction(el, action as CFString) == .success {
                        return true
                    }
                }
            }
            return false

        case .standardAction:
            let candidates = actionCandidates(for: tile, includeSingleTileParents: false)
            for el in candidates {
                let actions = axActionNames(el)
                if actions.contains(kAXShowMenuAction as String),
                   AXUIElementPerformAction(el, kAXShowMenuAction as CFString) == .success {
                    return true
                }
            }
            for el in candidates {
                if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                    return true
                }
            }
            return false
        }
    }

    private static func actionCandidates(for tile: AXUIElement, includeSingleTileParents: Bool) -> [AXUIElement] {
        var result: [AXUIElement] = [tile]
        appendDescendants(of: tile, depth: 0, maxDepth: 4, into: &result)
        if includeSingleTileParents {
            var current = tile
            for _ in 0..<2 {
                guard let parent = singleTileParent(of: current) else { break }
                result.append(parent)
                current = parent
            }
        }
        return result
    }

    private static func appendDescendants(of root: AXUIElement, depth: Int, maxDepth: Int, into result: inout [AXUIElement]) {
        guard depth < maxDepth else { return }
        for child in axChildren(of: root) {
            result.append(child)
            appendDescendants(of: child, depth: depth + 1, maxDepth: maxDepth, into: &result)
        }
    }

    private static func singleTileParent(of el: AXUIElement) -> AXUIElement? {
        var parentRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentRef) == .success,
              let parentRef, CFGetTypeID(parentRef) == AXUIElementGetTypeID() else { return nil }
        let parent = parentRef as! AXUIElement
        let role = axString(parent, kAXRoleAttribute) ?? ""
        if role == (kAXWindowRole as String) || role == (kAXApplicationRole as String) || role == (kAXScrollAreaRole as String) {
            return nil
        }
        let siblings = axChildren(of: parent)
        if siblings.count > 4 { return nil }
        for sib in siblings {
            if let id = axString(sib, kAXIdentifierAttribute),
               id.hasPrefix("controlcenter-"),
               !id.localizedCaseInsensitiveContains("screen-mirroring") {
                return nil
            }
        }
        return parent
    }

    private static func axActionNames(_ el: AXUIElement) -> [String] {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(el, &namesRef) == .success,
              let names = namesRef as? [String] else { return [] }
        return names
    }

    private static func customActionName(from rawAction: String) -> String? {
        guard rawAction.hasPrefix("Name:") else { return nil }
        let afterPrefix = rawAction.dropFirst(5)
        let firstLine = afterPrefix.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? afterPrefix
        let normalized = firstLine
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    private static func isShowDetailsAction(_ rawAction: String) -> Bool {
        guard let name = customActionName(from: rawAction) else { return false }
        return ControlCenterStrings.shared.showDetails.contains(name)
    }

    private static func isOtherCustomExpandAction(_ rawAction: String) -> Bool {
        guard let name = customActionName(from: rawAction) else { return false }
        return !ControlCenterStrings.shared.hideDetails.contains(name)
    }

    private static func controlCenterMenuBarItems(_ axApp: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        for attr in [kAXExtrasMenuBarAttribute, kAXMenuBarAttribute] {
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, attr as CFString, &barRef) == .success,
                  let barRef, CFGetTypeID(barRef) == AXUIElementGetTypeID() else { continue }
            let bar = barRef as! AXUIElement
            result.append(contentsOf: axChildren(of: bar))
        }
        return result
    }

    private static func axWindows(of axApp: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        func appendUnique(_ el: AXUIElement) {
            if !result.contains(where: { CFEqual($0, el) }) {
                result.append(el)
            }
        }
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, attr as CFString, &ref) == .success,
               let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() {
                appendUnique(ref as! AXUIElement)
            }
        }
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let wins = windowsRef as? [AXUIElement] {
            for win in wins { appendUnique(win) }
        }
        return result
    }

    private static func axChildren(of el: AXUIElement) -> [AXUIElement] {
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return [] }
        return children
    }

    private static func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func normalizedText(_ s: String) -> String {
        s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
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
                let norm = normalizedText(s)
                if ControlCenterStrings.shared.controlCenter.contains(where: { norm.contains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    private static func findScreenMirroringTile(in windows: [AXUIElement]) -> AXUIElement? {
        // Prefer exact Control Center identifier first to avoid matching unrelated containers.
        for win in windows {
            if let tile = findElement(in: win, matching: isScreenMirroringTileByIdentifier) {
                return tile
            }
        }
        for win in windows {
            if let tile = findElement(in: win, matching: isScreenMirroringTileByLabel) {
                return tile
            }
        }
        return nil
    }

    private static func isScreenMirroringTileByIdentifier(_ el: AXUIElement) -> Bool {
        guard let id = axString(el, kAXIdentifierAttribute) else { return false }
        return id == "controlcenter-screen-mirroring" || id.localizedCaseInsensitiveContains("controlcenter-screen-mirroring")
    }

    private static func isScreenMirroringTileByLabel(_ el: AXUIElement) -> Bool {
        let role = axString(el, kAXRoleAttribute) ?? ""
        let isActionableRole = role == (kAXButtonRole as String) || role == (kAXCheckBoxRole as String)
        if !isActionableRole {
            guard role == (kAXGroupRole as String), !axActionNames(el).isEmpty else { return false }
        }
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let s = axString(el, attr), matchesScreenMirroringText(s) { return true }
        }
        return false
    }

    private static func isScreenMirroringExpanded(in windows: [AXUIElement]) -> Bool {
        windows.contains(where: { findElement(in: $0, matching: isScreenMirroringExpandedView) != nil })
    }

    private static func isScreenMirroringExpandedView(_ el: AXUIElement) -> Bool {
        if let id = axString(el, kAXIdentifierAttribute),
           id.hasPrefix("screen-mirroring-") {
            return true
        }
        return false
    }

    private static func matchesScreenMirroringText(_ s: String) -> Bool {
        let norm = normalizedText(s)
        return ControlCenterStrings.shared.screenMirroring.contains(where: { norm.contains($0) })
    }

    private static func findElement(in root: AXUIElement, depth: Int = 0, matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        guard depth <= 20 else { return nil }
        if predicate(root) { return root }
        for child in axChildren(of: root) {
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

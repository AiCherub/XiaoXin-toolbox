import Foundation

// Makes the screenshot keys work like on Windows, using macOS's own screenshot shortcuts.
//
// On the ThinkBook 16p Gen 4 (checked with VoodooPS2's LogScanCodes):
//   F11 / PrtSc   sends e037 (Print Screen); VoodooPS2 passes it on as F13.
//   F10 / snip    sends Win+Shift+S (e05b 2a 1f), which reaches macOS as ⌘⇧S.
// So: F13 → "Screenshot and recording options" (the ⌘⇧5 toolbar, closest to Windows 11's
// Snipping Tool), and ⌘⇧S → "Copy picture of selected area to the clipboard" (what Win+Shift+S does).
// ⌘⇧S then no longer reaches apps (Save As / Duplicate); turning this off puts the old shortcuts back.

public enum ScreenshotKeys {
    static let domain = "com.apple.symbolichotkeys" as CFString
    static let key = "AppleSymbolicHotKeys" as CFString
    static let savedKey = "screenshotKeysSaved"

    // Symbolic hot key ids and the bindings we install: (character, virtual key code, modifier flags).
    static let areaToClipboard = "31"   // default ⌃⇧⌘4
    static let toolbar = "184"          // default ⇧⌘5
    static let ours: [String: [Int]] = [
        areaToClipboard: [115, 1, 0x120000],    // 's', kVK_ANSI_S, ⌘⇧
        toolbar: [65535, 105, 0x800000],        // no char, kVK_F13, function-key flag
    ]

    static func read() -> [String: Any] {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(key, domain) as? [String: Any] ?? [:]
    }

    static func binding(_ all: [String: Any], _ id: String) -> [Int]? {
        guard let e = all[id] as? [String: Any], (e["enabled"] as? Bool) ?? true,
              let v = e["value"] as? [String: Any], let p = v["parameters"] as? [Int] else { return nil }
        return p
    }

    public static var isOn: Bool {
        let all = read()
        return ours.allSatisfy { binding(all, $0.key) == $0.value }
    }

    public static func set(_ on: Bool) {
        var all = read()
        // The app's own defaults, so the app and tbctl share what was saved.
        let ud = UserDefaults(suiteName: "local.thinkbook.Toolbox") ?? .standard
        if on {
            guard !isOn else { return }
            // Remember what was there (nil = macOS default) so "off" restores it exactly.
            var saved: [String: Any] = [:]
            for id in ours.keys { saved[id] = all[id] ?? "default" }
            ud.set(saved, forKey: savedKey)
            for (id, p) in ours {
                all[id] = ["enabled": true, "value": ["type": "standard", "parameters": p]] as [String: Any]
            }
        } else {
            let saved = ud.dictionary(forKey: savedKey) ?? [:]
            for id in ours.keys {
                if let old = saved[id] as? [String: Any] { all[id] = old } else { all.removeValue(forKey: id) }
            }
            ud.removeObject(forKey: savedKey)
        }
        CFPreferencesSetAppValue(key, all as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
        apply()
    }

    /// Makes the running session pick up the new shortcuts without logging out.
    static func apply() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        p.arguments = ["-u"]
        try? p.run()
        p.waitUntilExit()
    }
}

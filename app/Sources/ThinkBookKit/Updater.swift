import Foundation
import CryptoKit

// In-app updates from the GitHub releases of pandariayu/thinkbook-toolbox (public, so no token).
//
//   check():   GET /repos/…/releases/latest, compare its tag with this app's version.
//   install(): download ThinkBookToolbox-<v>.dmg and its .sha256, check the hash, mount the DMG,
//              check the app inside (bundle id, version, valid signature with our designated
//              requirement), copy it next to the running app, then quit and let a tiny shell
//              script swap the two and relaunch.
//
// The app is ad-hoc signed, so these checks protect against a broken or wrong download, not
// against someone who controls the GitHub repo: trust is GitHub + HTTPS, as with a manual download.

public struct AppRelease: Equatable, Sendable {
    public let version: String
    public let notes: String
    let dmgURL: URL
    let sha256URL: URL
}

public enum UpdateError: Error, CustomStringConvertible {
    case badResponse(String)
    case noAsset
    case hashMismatch
    case badApp(String)
    case cannotWrite(String)

    public var description: String {
        switch self {
        case .badResponse(let why): return L("Could not check for updates: %@", why)
        case .noAsset: return L("The latest release has no DMG to install.")
        case .hashMismatch: return L("The download is damaged (SHA-256 mismatch). Nothing was installed.")
        case .badApp(let why): return L("The downloaded app failed a check (%@). Nothing was installed.", why)
        case .cannotWrite(let path): return L("Can't replace the app in %@. Move ThinkBook Toolbox to Applications, or update it from the DMG by hand.", path)
        }
    }
}

public enum Updater {
    public static let repo = "pandariayu/thinkbook-toolbox"
    static let bundleID = "local.thinkbook.Toolbox"

    public static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// "1.10.0" > "1.9.2"; a leading "v" is ignored. Pre-releases ("1.10.0-beta.2") sort before
    /// the release they lead to ("1.10.0"), so a beta build still updates to the official version.
    /// (Betas are published as GitHub pre-releases, which /releases/latest never returns, so the
    /// updater itself only ever offers official versions.)
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func split(_ s: String) -> (core: [Int], pre: String?) {
            let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let halves = t.split(separator: "-", maxSplits: 1).map(String.init)
            let core = (halves.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
            return (core, halves.count > 1 ? halves[1] : nil)
        }
        let (x, xp) = split(a), (y, yp) = split(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        switch (xp, yp) {
        case (nil, nil): return false
        case (nil, _?): return true            // 1.10.0 > 1.10.0-beta.1
        case (_?, nil): return false           // 1.10.0-beta.1 < 1.10.0
        case let (p?, q?):                     // beta.2 > beta.1, beta.10 > beta.9
            return p.compare(q, options: .numeric) == .orderedDescending
        }
    }

    /// The latest release if it is newer than this app, else nil.
    public static func check() async throws -> AppRelease? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("ThinkBookToolbox/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        // GitHub marks this reply cacheable for 60 s; never answer "up to date" from a stale copy.
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw UpdateError.badResponse("no response") }
        guard http.statusCode == 200 else { throw UpdateError.badResponse("HTTP \(http.statusCode)") }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { throw UpdateError.badResponse("unexpected reply") }
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard isNewer(version, than: currentVersion) else { return nil }
        let assets = json["assets"] as? [[String: Any]] ?? []
        func asset(_ name: String) -> URL? {
            assets.first { $0["name"] as? String == name }
                .flatMap { $0["browser_download_url"] as? String }.flatMap(URL.init(string:))
        }
        guard let dmg = asset("ThinkBookToolbox-\(version).dmg"),
              let sha = asset("ThinkBookToolbox-\(version).dmg.sha256") else { throw UpdateError.noAsset }
        return AppRelease(version: version, notes: json["body"] as? String ?? "", dmgURL: dmg, sha256URL: sha)
    }

    /// Downloads, checks and stages the update, then starts the swap-and-relaunch helper.
    /// The caller must quit the app right after this returns. `step` reports progress text.
    public static func install(_ r: AppRelease, step: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        let target = Bundle.main.bundleURL                       // e.g. /Applications/ThinkBookToolbox.app
        let parent = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path), fm.isWritableFile(atPath: target.path) else {
            throw UpdateError.cannotWrite(parent.path)
        }

        let work = fm.temporaryDirectory.appendingPathComponent("ThinkBookToolbox-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        // 1. Download
        step(L("Downloading %@…", r.version))
        let dmg = work.appendingPathComponent("ThinkBookToolbox-\(r.version).dmg")
        let (tmpDMG, dmgResp) = try await URLSession.shared.download(from: r.dmgURL)
        guard (dmgResp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badResponse("DMG download failed") }
        try fm.moveItem(at: tmpDMG, to: dmg)
        let (shaData, _) = try await URLSession.shared.data(from: r.sha256URL)

        // 2. Hash
        step(L("Checking the download…"))
        let expected = String(decoding: shaData, as: UTF8.self).split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased()
        let actual = SHA256.hash(data: try Data(contentsOf: dmg, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        guard let expected, expected == actual else { throw UpdateError.hashMismatch }

        // 3. Mount and check the app inside
        let mount = work.appendingPathComponent("mnt")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try Shell.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        defer { _ = try? Shell.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }

        guard let appName = try fm.contentsOfDirectory(atPath: mount.path).first(where: { $0.hasSuffix(".app") }) else {
            throw UpdateError.badApp("no app in the DMG")
        }
        let newApp = mount.appendingPathComponent(appName)
        guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == bundleID else { throw UpdateError.badApp("bundle id") }
        guard info["CFBundleShortVersionString"] as? String == r.version else { throw UpdateError.badApp("version") }
        do {
            try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict",
                                                "-R=identifier \"\(bundleID)\"", newApp.path])
        } catch {
            throw UpdateError.badApp("signature")
        }

        // 4. Stage next to the running app (same volume, so the final swap is a rename)
        step(L("Installing…"))
        let staged = parent.appendingPathComponent(".ThinkBookToolbox-\(r.version).app")
        try? fm.removeItem(at: staged)
        try Shell.run("/usr/bin/ditto", [newApp.path, staged.path])

        // 5. Swap and relaunch after we quit. The old copy goes to the user's Trash.
        let script = work.appendingPathComponent("swap.sh")
        try """
        #!/bin/sh
        # Waits for ThinkBook Toolbox (pid $1) to quit, swaps in the staged copy, relaunches it.
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        TRASH="$HOME/.Trash/ThinkBookToolbox-old-$(date +%Y%m%d-%H%M%S).app"
        mv "$2" "$TRASH" && mv "$3" "$2" || { mv "$TRASH" "$2" 2>/dev/null; open "$2"; exit 1; }
        open "$2"
        rm -rf "$4"
        """.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), target.path, staged.path, work.path]
        try p.run()   // keeps running after we quit (reparented to launchd)
    }
}

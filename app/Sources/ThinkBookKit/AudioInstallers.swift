import Foundation
import CryptoKit

// Installers for the companion audio drivers. Each one follows the steps in its repo's README,
// downloads a pinned commit, and checks pinned SHA-256 hashes before copying anything to the EFI
// or running anything as root.

public typealias Log = @Sendable (String) -> Void

func sha256(_ url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}

func download(_ repo: String, commit: String, into dir: URL, log: Log) throws -> URL {
    let fm = FileManager.default
    try? fm.removeItem(at: dir)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let zip = dir.appendingPathComponent("source.zip")
    log(L("Downloading %@ @ %@…", repo, String(commit.prefix(7))))
    try Shell.run("/usr/bin/curl", ["-fsSL", "--retry", "2", "-o", zip.path,
                                    "https://codeload.github.com/pandariayu/\(repo)/zip/\(commit)"])
    try Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
    let root = dir.appendingPathComponent("\(repo)-\(commit)")
    guard fm.fileExists(atPath: root.path) else { throw ShellError(L("Unexpected archive layout")) }
    return root
}

func verify(_ root: URL, _ hashes: [String: String], log: Log) throws {
    for (path, want) in hashes.sorted(by: { $0.key < $1.key }) {
        let got = try sha256(root.appendingPathComponent(path))
        guard got == want else { throw ShellError(L("Hash mismatch for %@; refusing to install.", path)) }
    }
    log(L("Verified %ld files against pinned SHA-256 hashes.", hashes.count))
}

func workDir(_ name: String) -> URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ThinkBookToolbox/\(name)", isDirectory: true)
}

func timestamp() -> String {
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date())
}

public func mountEFI(_ device: String, log: @escaping Log) throws {
    guard device.range(of: #"^disk\d+s\d+$"#, options: .regularExpression) != nil else { throw ShellError("Bad device") }
    try Shell.runAsAdmin(script: "/usr/sbin/diskutil mount \"$1\"", arguments: [device],
                         prompt: "ThinkBook Toolbox needs to mount the EFI partition \(device).", onLine: log)
}

// MARK: - Speakers

public enum SpeakerInstaller {
    public static let repo = "ThinkBook16p-Gen4-macOS-Speakers"
    public static let commit = "879121934a17331c89dfc663bc7687a51f58e538"
    static let hashes = [
        "EFI/OC/Kexts/AppleALC.kext/Contents/Info.plist": "20c07857173107ba3d63be1fb2cc4f0b360045c4596bc5a9e6059f0326649f0f",
        "EFI/OC/Kexts/AppleALC.kext/Contents/MacOS/AppleALC": "bd86aae24caaee11de692d023fa9bad1fb79cf89fb96b7e251d1a671488771d1",
        "EFI/OC/Kexts/ThinkBookCirrusInit.kext/Contents/Info.plist": "2788400a691e5759db3959a6d4fc3f32eb3e1193cea8de88d555315861fe13b2",
        "EFI/OC/Kexts/ThinkBookCirrusInit.kext/Contents/MacOS/CirrusAudioFixup": "aa08ec310a0bb409e57bb45a200e4b7399977079a64c304ad540a7579d17ba81",
        "EFI/OC/Kexts/ThinkBookCirrusInit.kext/Contents/Resources/LICENSE.cirrus": "ff6e5ab98d3e3c50d9e750580059bc23a0663a5613659828d0536db44c38f4e0",
        "EFI/OC/Kexts/ThinkBookI2C7Match.kext/Contents/Info.plist": "fb2876c76082c3327cb04e7d37a7a5d75b971330ab95136a0ece4c78026cad1f",
    ]
    static let repoKexts = ["AppleALC.kext", "ThinkBookCirrusInit.kext", "ThinkBookI2C7Match.kext"]
    public static let simpleHDAPage = URL(string: "https://github.com/laobamac/SimpleHDA/releases")!

    static func entry(_ bundle: String, exec: String, arch: String, minKernel: String, comment: String) -> [String: Any] {
        ["Arch": arch, "BundlePath": bundle, "Comment": comment, "Enabled": true,
         "ExecutablePath": exec, "MaxKernel": "", "MinKernel": minKernel, "PlistPath": "Contents/Info.plist"]
    }
    static let appleALC = entry("AppleALC.kext", exec: "Contents/MacOS/AppleALC", arch: "x86_64", minKernel: "25.0.0",
                                comment: "Custom AppleALC 1.9.8 with ALC287 layout 66 (ThinkBook Toolbox)")
    static let simpleHDA = entry("SimpleHDA.kext", exec: "Contents/MacOS/SimpleHDA", arch: "x86_64", minKernel: "25.0.0",
                                 comment: "SimpleHDA Tahoe (ThinkBook Toolbox)")
    static let i2c7 = entry("ThinkBookI2C7Match.kext", exec: "", arch: "Any", minKernel: "",
                            comment: "VoodooI2C match for I2C7 8086:51D9 (ThinkBook Toolbox)")
    static let cirrus = entry("ThinkBookCirrusInit.kext", exec: "Contents/MacOS/CirrusAudioFixup", arch: "x86_64", minKernel: "25.0.0",
                              comment: "CirrusAudioFixup 1.2.1 patched for 17AA:38AB (ThinkBook Toolbox)")

    public struct Plan {
        public var config: [String: Any]
        public var changes: [String]
    }

    /// Merges the speaker setup into an OpenCore config, keeping the kext order the README requires.
    public static func plan(_ original: [String: Any]) throws -> Plan {
        var config = original
        var changes: [String] = []
        var kernel = config["Kernel"] as? [String: Any] ?? [:]
        var add = kernel["Add"] as? [[String: Any]] ?? []

        func index(_ bundle: String) -> Int? { add.firstIndex { ($0["BundlePath"] as? String) == bundle } }
        func enabled(_ i: Int) -> Bool { add[i]["Enabled"] as? Bool ?? false }

        guard let lilu = index("Lilu.kext"), enabled(lilu) else {
            throw ShellError(L("Lilu.kext is not enabled in this config. Install Lilu first."))
        }
        guard let voodoo = index("VoodooI2C.kext"), enabled(voodoo) else {
            throw ShellError(L("VoodooI2C.kext is not enabled in this config. Install VoodooI2C 2.9.1 first."))
        }

        /// Makes sure `entry` exists, is enabled and sits after `anchor`.
        func ensure(_ entry: [String: Any], after anchor: String?) {
            let name = entry["BundlePath"] as! String
            if let i = index(name) {
                if !enabled(i) { add[i]["Enabled"] = true; changes.append(L("Enable %@", name)) }
                if let anchor, let a = index(anchor), i < a {
                    let e = add.remove(at: i)
                    add.insert(e, at: index(anchor)! + 1)
                    changes.append(L("Move %@ after %@", name, anchor))
                }
            } else if let anchor, let a = index(anchor) {
                add.insert(entry, at: a + 1)
                changes.append(L("Add %@ after %@", name, anchor))
            } else {
                add.append(entry)
                changes.append(L("Add %@ at the end", name))
            }
        }
        ensure(appleALC, after: "Lilu.kext")
        ensure(simpleHDA, after: "AppleALC.kext")
        ensure(i2c7, after: "VoodooI2C.kext")
        // Cirrus must come after every VoodooI2C entry; last is fine.
        let lastVoodoo = add.lastIndex { ($0["BundlePath"] as? String ?? "").contains("VoodooI2C") } ?? voodoo
        if let i = index("ThinkBookCirrusInit.kext"), i < lastVoodoo {
            add.append(add.remove(at: i)); changes.append(L("Move %@ to the end", "ThinkBookCirrusInit.kext"))
        }
        ensure(cirrus, after: nil)

        for i in add.indices where (add[i]["BundlePath"] as? String ?? "").contains("VoodooHDA") && enabled(i) {
            add[i]["Enabled"] = false; changes.append(L("Disable %@", "\(add[i]["BundlePath"]!)"))
        }
        kernel["Add"] = add

        var block = kernel["Block"] as? [[String: Any]] ?? []
        if let i = block.firstIndex(where: { ($0["Identifier"] as? String) == "org.voodoo.driver.VoodooHDA" }) {
            if !(block[i]["Enabled"] as? Bool ?? false) { block[i]["Enabled"] = true; changes.append(L("Enable the VoodooHDA block")) }
        } else {
            block.append(["Arch": "x86_64", "Comment": "Block VoodooHDA (ThinkBook Toolbox speakers)", "Enabled": true,
                          "Identifier": "org.voodoo.driver.VoodooHDA", "MaxKernel": "", "MinKernel": "25.0.0",
                          "Strategy": "Exclude"])
            changes.append(L("Block VoodooHDA"))
        }
        kernel["Block"] = block
        config["Kernel"] = kernel

        let hdefPath = "PciRoot(0x0)/Pci(0x1F,0x3)"
        let layout66 = Data([0x42, 0, 0, 0])
        var dp = config["DeviceProperties"] as? [String: Any] ?? [:]
        var dpAdd = dp["Add"] as? [String: Any] ?? [:]
        var hdef = dpAdd[hdefPath] as? [String: Any] ?? [:]
        if hdef["layout-id"] as? Data != layout66 {
            hdef["layout-id"] = layout66; changes.append(L("Set HDEF layout-id to 66"))
        }
        dpAdd[hdefPath] = hdef; dp["Add"] = dpAdd; config["DeviceProperties"] = dp

        let guid = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
        if var nv = config["NVRAM"] as? [String: Any], var nvAdd = nv["Add"] as? [String: Any],
           var vars = nvAdd[guid] as? [String: Any], let args = vars["boot-args"] as? String {
            let kept = args.split(separator: " ").filter { !$0.hasPrefix("alcid=") }.joined(separator: " ")
            if kept != args {
                vars["boot-args"] = kept; nvAdd[guid] = vars; nv["Add"] = nvAdd; config["NVRAM"] = nv
                changes.append(L("Remove alcid= from boot-args"))
            }
        }
        return Plan(config: config, changes: changes)
    }

    public struct Prepared {
        public let efi: EFIPartition
        public let stage: URL
        public let originalHash: String
        public let changes: [String]
        public let kextsToCopy: [String]
        public let backup: URL
    }

    /// Downloads, verifies and stages everything, and backs up the current config + kexts.
    /// Writes nothing to the EFI.
    public static func prepare(efi: EFIPartition, simpleHDA: URL?, log: @escaping Log) throws -> Prepared {
        guard let configURL = efi.configURL, let mount = efi.mountPoint else { throw ShellError(L("Mount the EFI first.")) }
        let fm = FileManager.default
        let kextsDir = URL(fileURLWithPath: mount).appendingPathComponent("EFI/OC/Kexts")
        let configData = try Data(contentsOf: configURL)
        let originalHash = SHA256.hash(data: configData).map { String(format: "%02x", $0) }.joined()
        guard let config = try PropertyListSerialization.propertyList(from: configData, format: nil) as? [String: Any]
        else { throw ShellError(L("config.plist is not a dictionary")) }

        let work = workDir("speakers")
        let src = try download(repo, commit: commit, into: work.appendingPathComponent("download"), log: log)
        try verify(src, hashes, log: log)

        let stage = work.appendingPathComponent("stage")
        try? fm.removeItem(at: stage)
        try fm.createDirectory(at: stage.appendingPathComponent("kexts"), withIntermediateDirectories: true)

        // Which kexts differ from what's on the EFI?
        func same(_ a: URL, _ b: URL) -> Bool {
            guard let ea = fm.enumerator(at: a, includingPropertiesForKeys: nil) else { return false }
            for case let f as URL in ea where !f.hasDirectoryPath {
                let rel = f.path.dropFirst(a.path.count)
                guard let h1 = try? sha256(f), let h2 = try? sha256(URL(fileURLWithPath: b.path + rel)), h1 == h2 else { return false }
            }
            return true
        }
        var toCopy: [String] = []
        for k in repoKexts {
            let from = src.appendingPathComponent("EFI/OC/Kexts/\(k)")
            if same(from, kextsDir.appendingPathComponent(k)) { log(L("%@: already up to date", k)); continue }
            try fm.copyItem(at: from, to: stage.appendingPathComponent("kexts/\(k)"))
            toCopy.append(k)
        }
        // SimpleHDA is not redistributable: use the one on the EFI, or one the user downloaded.
        let existing = kextsDir.appendingPathComponent("SimpleHDA.kext")
        if let simpleHDA {
            let id = NSDictionary(contentsOf: simpleHDA.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String
            guard id == "cn.laobamac.SimpleHDA" else { throw ShellError(L("That is not SimpleHDA.kext (bundle id %@).", id ?? "missing")) }
            if !same(simpleHDA, existing) {
                try fm.copyItem(at: simpleHDA, to: stage.appendingPathComponent("kexts/SimpleHDA.kext"))
                toCopy.append("SimpleHDA.kext")
            }
        } else if !fm.fileExists(atPath: existing.path) {
            throw ShellError(L("SimpleHDA.kext is needed. Download SimpleHDA for Tahoe 1.0.2, unzip it, then choose SimpleHDA.kext."))
        }

        let plan = try plan(config)
        let out = try PropertyListSerialization.data(fromPropertyList: plan.config, format: .xml, options: 0)
        try out.write(to: stage.appendingPathComponent("config.plist"))

        // Backup (as the user, before any root step) — only when something will change
        if plan.changes.isEmpty && toCopy.isEmpty {
            return Prepared(efi: efi, stage: stage, originalHash: originalHash, changes: [], kextsToCopy: [],
                            backup: URL(fileURLWithPath: NSTemporaryDirectory()))
        }
        let backup = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ThinkBookToolbox Backups/\(timestamp())-speakers-\(efi.volumeName.isEmpty ? efi.device : efi.volumeName)")
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try configData.write(to: backup.appendingPathComponent("config.plist"))
        for k in toCopy where fm.fileExists(atPath: kextsDir.appendingPathComponent(k).path) {
            try fm.copyItem(at: kextsDir.appendingPathComponent(k), to: backup.appendingPathComponent(k))
        }
        log(toCopy.isEmpty ? L("Backed up config.plist to %@", backup.path) : L("Backed up config.plist and the kexts being replaced to %@", backup.path))

        return Prepared(efi: efi, stage: stage, originalHash: originalHash, changes: plan.changes,
                        kextsToCopy: toCopy, backup: backup)
    }

    static let applyScript = #"""
    set -euo pipefail
    OC="$1/EFI/OC"; STAGE="$2"; WANT="$3"
    CFG="$OC/config.plist"
    GOT=$(shasum -a 256 "$CFG" | cut -d' ' -f1)
    [ "$GOT" = "$WANT" ] || { echo "config.plist changed since it was read; nothing written."; exit 1; }
    plutil -lint "$STAGE/config.plist" >/dev/null
    for k in "$STAGE"/kexts/*.kext; do
      [ -e "$k" ] || continue
      n=$(basename "$k")
      rm -rf "$OC/Kexts/$n.tbt-new"
      ditto "$k" "$OC/Kexts/$n.tbt-new"
      rm -rf "$OC/Kexts/$n"
      mv "$OC/Kexts/$n.tbt-new" "$OC/Kexts/$n"
      echo "Copied $n"
    done
    cp "$STAGE/config.plist" "$CFG.tbt-new"
    mv "$CFG.tbt-new" "$CFG"
    sync
    echo "Updated config.plist"
    """#

    public static func apply(_ p: Prepared, log: @escaping Log) throws {
        guard let mount = p.efi.mountPoint else { throw ShellError(L("EFI is not mounted")) }
        try Shell.runAsAdmin(script: applyScript, arguments: [mount, p.stage.path, p.originalHash],
                             prompt: "ThinkBook Toolbox will install the speaker drivers to \(p.efi.volumeName).",
                             onLine: log)
        log(L("Done. Restart from this EFI, then pick Internal Speakers in Sound settings (start at low volume)."))
    }
}

// MARK: - Microphone

public enum MicInstaller {
    public static let repo = "ThinkBook16p-Gen4-macOS-Microphone"
    public static let commit = "cb8a6be8ef742a79abc5c1c48a16cac31028e483"
    static let rootScripts = [
        "thinkbook/install-driver.sh": "7edc759205490b58bb2fe52a4a96a068b960ddebd2f800f58b30f7312196ddd6",
        "thinkbook/install-autostart.sh": "d5025d7f75dd3d3af7ddb5b11ab91ddf21841372b02e1009b44278db3ee6a7be",
    ]
    static var sourceDir: URL { workDir("microphone") }

    public static func hasCommandLineTools() -> Bool {
        (try? Shell.run("/usr/bin/xcode-select", ["-p"])) != nil
    }

    static func fetch(log: @escaping Log) throws -> URL {
        let src = try download(repo, commit: commit, into: sourceDir, log: log)
        try verify(src, rootScripts, log: log)
        return src
    }

    /// Runs one of the repo's root scripts after re-checking its pinned hash as root.
    static func runRootScript(_ src: URL, _ scripts: [String], args: [String] = [], prompt: String, log: @escaping Log) throws {
        var body = "set -euo pipefail\ncd \"$1\"\n"
        for s in scripts {
            body += "[ \"$(shasum -a 256 '\(s)' | cut -d' ' -f1)\" = '\(rootScripts[s]!)' ] || { echo 'Hash mismatch for \(s)'; exit 1; }\n"
        }
        for s in scripts { body += "bash '\(s)' \(args.map(Shell.shellQuote).joined(separator: " "))\n" }
        try Shell.runAsAdmin(script: body, arguments: [src.path], prompt: prompt, onLine: log)
    }

    /// Download → build locally (as the README intends) → install driver + auto switch-on.
    public static func install(log: @escaping Log) throws {
        let status = MicStatus.read()
        guard status.isSupportedHardware == true else { throw ShellError(L("This laptop's audio controller is not supported by the mic driver.")) }
        guard !status.kextInstalled else { throw ShellError(L("The mic driver is already installed.")) }
        guard hasCommandLineTools() else {
            _ = try? Shell.run("/usr/bin/xcode-select", ["--install"])
            throw ShellError(L("Xcode Command Line Tools are needed to build the driver. Install them from the dialog, then try again."))
        }
        let src = try fetch(log: log)
        log(L("Fetching checksum-verified SOF firmware and MacKernelSDK…"))
        try Shell.run("/usr/bin/python3", ["tools/fetch-dependencies.py"], cwd: src, onLine: log)
        log(L("Building the driver (nothing is installed by this step)…"))
        try Shell.run("/bin/bash", ["Build.command"], cwd: src, onLine: log)
        try runRootScript(src, ["thinkbook/install-driver.sh", "thinkbook/install-autostart.sh"],
                          prompt: "ThinkBook Toolbox will install the internal microphone driver.", log: log)
        log(L("Next: if macOS asks, open System Settings › Privacy & Security, click Allow, then restart."))
    }

    public static func installAutostart(log: @escaping Log) throws {
        let src = try fetch(log: log)
        try runRootScript(src, ["thinkbook/install-autostart.sh"],
                          prompt: "ThinkBook Toolbox will switch the microphone on automatically after login.", log: log)
    }

    public static func removeAutostart(log: @escaping Log) throws {
        let src = try fetch(log: log)
        try runRootScript(src, ["thinkbook/install-autostart.sh"], args: ["--remove"],
                          prompt: "ThinkBook Toolbox will stop switching the microphone on at login.", log: log)
    }

    /// Publishes the input now (the same thing the login service does).
    public static func switchOn(log: @escaping Log) throws {
        try Shell.runAsAdmin(script: "exec \"$1\"", arguments: [MicStatus.helperPath],
                             prompt: "ThinkBook Toolbox will switch the internal microphone on.", onLine: log)
    }
}

import Foundation

public struct ShellError: Error, CustomStringConvertible {
    public let description: String
    public var output: String = ""
    public init(_ description: String, output: String = "") { self.description = description; self.output = output }
}

/// Runs helper processes for the driver installers.
public enum Shell {
    /// Runs a program as the current user. Output (stdout + stderr) is streamed line by line to
    /// `onLine` and also returned. Throws if the exit status is not 0.
    @discardableResult
    public static func run(_ executable: String, _ arguments: [String] = [], cwd: URL? = nil,
                           environment: [String: String]? = nil,
                           onLine: ((String) -> Void)? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        if let cwd { p.currentDirectoryURL = cwd }
        if let environment {
            p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice

        var output = Data()
        var pending = Data()
        let lock = NSLock()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            guard !chunk.isEmpty else { return }
            lock.lock(); defer { lock.unlock() }
            output.append(chunk)
            pending.append(chunk)
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...nl)
                onLine?(line)
            }
        }
        try p.run()
        p.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        lock.lock()
        output.append(rest); pending.append(rest)
        if !pending.isEmpty { onLine?(String(decoding: pending, as: UTF8.self)) }
        lock.unlock()

        let text = String(decoding: output, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw ShellError(L("%@ failed (exit %ld)", (executable as NSString).lastPathComponent, Int(p.terminationStatus)), output: text)
        }
        return text
    }

    /// Runs a bash script as root. macOS shows its own administrator password dialog; the
    /// password never passes through this app. The script is written to a private 0700 folder.
    @discardableResult
    public static func runAsAdmin(script: String, arguments: [String] = [], prompt: String,
                                  onLine: ((String) -> Void)? = nil) throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThinkBookToolbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("step.sh")
        try script.write(to: file, atomically: true, encoding: .utf8)

        let command = (["/bin/bash", file.path] + arguments).map(shellQuote).joined(separator: " ") + " 2>&1"
        let apple = "do shell script \(appleQuote(command)) with administrator privileges with prompt \(appleQuote(prompt))"
        do {
            // do shell script returns lines separated by \r
            let out = try run("/usr/bin/osascript", ["-e", apple]).replacingOccurrences(of: "\r", with: "\n")
            out.split(separator: "\n", omittingEmptySubsequences: false).forEach { onLine?(String($0)) }
            return out
        } catch let e as ShellError {
            // osascript reports the script's output (or "User canceled") on failure
            e.output.replacingOccurrences(of: "\r", with: "\n").split(separator: "\n").forEach { onLine?(String($0)) }
            if e.output.contains("-128") { throw ShellError(L("Cancelled at the password prompt.")) }
            throw ShellError(L("The administrator step failed. See the log."))
        }
    }

    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleQuote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

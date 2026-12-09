import Foundation

public struct ShellError: Error, CustomStringConvertible {
    public let description: String
    public var output: String = ""
    public init(_ description: String, output: String = "") { self.description = description; self.output = output }
}

/// Runs helper processes.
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
}

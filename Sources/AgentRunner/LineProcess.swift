import Core
import Foundation

/// Finds harness executables. GUI apps get a minimal PATH, so also look in the
/// usual user install locations and finally ask the user's login shell.
public enum ExecutableResolver {
    static var extraDirs: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin", "\(home)/.opencode/bin", "\(home)/.bun/bin", "\(home)/.npm-global/bin", "\(home)/.cargo/bin",
                "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    }

    public static var searchPath: String {
        let current = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (current + extraDirs).filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    public static func resolve(_ name: String) -> String? {
        let fm = FileManager.default
        if name.contains("/") {
            let p = (name as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: p) ? p : nil
        }
        for dir in searchPath.split(separator: ":") {
            let p = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        // Last resort: the login shell's PATH.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v -- \"$0\"", name]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.terminate(); return nil }
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.hasPrefix("/") && fm.isExecutableFile(atPath: s) ? s : nil
    }

    /// Splits `opencode acp --flag "two words"` into words (double/single quotes only).
    public static func split(_ command: String) -> [String] {
        var words: [String] = []
        var cur = ""
        var quote: Character?
        var hasWord = false
        for ch in command {
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                hasWord = true
            } else if ch == " " || ch == "\t" {
                if hasWord || !cur.isEmpty { words.append(cur); cur = ""; hasWord = false }
            } else {
                cur.append(ch)
            }
        }
        if hasWord || !cur.isEmpty { words.append(cur) }
        return words
    }
}

/// A child process whose stdout/stderr arrive line by line.
public final class LineProcess: @unchecked Sendable {
    public let executable: String
    public let arguments: [String]
    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let inPipe: Pipe?
    private let queue = DispatchQueue(label: "totododo.lineprocess")
    private var outBuf = Data()
    private var errBuf = Data()
    private var exitCont: CheckedContinuation<Int32, Never>?
    private var exitCode: Int32?
    private var openStreams = 2

    public var onStdout: (@Sendable (String) -> Void)?
    public var onStderr: (@Sendable (String) -> Void)?

    public init(executable: String, arguments: [String], workingDirectory: URL, environment: [String: String], interactiveStdin: Bool) {
        self.executable = executable
        self.arguments = arguments
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = environment
        process.standardOutput = outPipe
        process.standardError = errPipe
        if interactiveStdin {
            let p = Pipe()
            inPipe = p
            process.standardInput = p
        } else {
            inPipe = nil
            process.standardInput = FileHandle.nullDevice
        }
    }

    public var pid: Int32 { process.processIdentifier }
    public var isRunning: Bool { process.isRunning }

    public func start() throws {
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            self?.queue.async { self?.consume(d, err: false) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            self?.queue.async { self?.consume(d, err: true) }
        }
        process.terminationHandler = { [weak self] p in
            self?.queue.async {
                self?.exitCode = p.terminationStatus
                self?.finishIfDone()
            }
        }
        try process.run()
    }

    private func consume(_ d: Data, err: Bool) {
        if d.isEmpty {
            // EOF
            if err { errPipe.fileHandleForReading.readabilityHandler = nil } else { outPipe.fileHandleForReading.readabilityHandler = nil }
            flush(err: err, all: true)
            openStreams -= 1
            finishIfDone()
            return
        }
        if err { errBuf.append(d) } else { outBuf.append(d) }
        flush(err: err, all: false)
    }

    private func flush(err: Bool, all: Bool) {
        var buf = err ? errBuf : outBuf
        let cb = err ? onStderr : onStdout
        while let nl = buf.firstIndex(of: 0x0A) {
            let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
            buf = Data(buf[buf.index(after: nl)...])
            cb?(line)
        }
        if all, !buf.isEmpty {
            cb?(String(decoding: buf, as: UTF8.self))
            buf = Data()
        }
        if err { errBuf = buf } else { outBuf = buf }
    }

    private func finishIfDone() {
        guard let code = exitCode, openStreams <= 0 else { return }
        exitCont?.resume(returning: code)
        exitCont = nil
    }

    /// Waits for exit and for both output streams to drain.
    public func wait() async -> Int32 {
        await withCheckedContinuation { c in
            queue.async {
                if let code = self.exitCode, self.openStreams <= 0 {
                    c.resume(returning: code)
                } else {
                    self.exitCont = c
                }
            }
        }
    }

    public func write(_ line: String) {
        guard let inPipe else { return }
        let data = Data((line + "\n").utf8)
        try? inPipe.fileHandleForWriting.write(contentsOf: data)
    }

    public func closeStdin() {
        try? inPipe?.fileHandleForWriting.close()
    }

    /// SIGTERM, then SIGKILL after `grace` seconds.
    public func terminate(grace: TimeInterval = 5) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [weak self] in
            if self?.process.isRunning == true { kill(pid, SIGKILL) }
        }
    }
}

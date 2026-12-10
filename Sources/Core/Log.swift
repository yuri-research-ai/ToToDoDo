import Foundation
import os

public enum LogLevel: Int, Comparable, Sendable, CaseIterable {
    case debug = 0, info, warn, error

    public var name: String {
        switch self {
        case .debug: "debug"
        case .info: "info"
        case .warn: "warn"
        case .error: "error"
        }
    }

    public init?(name: String) {
        guard let l = LogLevel.allCases.first(where: { $0.name == name }) else { return nil }
        self = l
    }

    public static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }
}

public enum LogCategory: String, Sendable, CaseIterable {
    case ui, db, mcp, agent, permission, outbox, notify, hotkey, update, lifecycle
}

/// A value attached to a log line. Kept small so call sites stay readable.
public enum LogValue: Sendable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case json(String) // already-encoded JSON, embedded verbatim
}

extension LogValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral {
    public init(stringLiteral v: String) { self = .string(v) }
    public init(integerLiteral v: Int) { self = .int(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(floatLiteral v: Double) { self = .double(v) }
}

public extension LogValue {
    static func of(_ s: String?) -> LogValue { .string(s ?? "") }
}

/// Structured JSONL logger. One line per event in `app.jsonl`, mirrored to the
/// unified system log. Thread-safe; writes happen on a private serial queue.
public final class Log: @unchecked Sendable {
    public static let shared = Log()

    public struct Config: Sendable {
        public var directory: URL
        public var maxFileBytes: Int
        public var maxAgeDays: Int
        public var keepRotated: Int
        public var mirrorToOSLog: Bool

        public init(directory: URL, maxFileBytes: Int = 20 * 1024 * 1024, maxAgeDays: Int = 14, keepRotated: Int = 5, mirrorToOSLog: Bool = true) {
            self.directory = directory
            self.maxFileBytes = maxFileBytes
            self.maxAgeDays = maxAgeDays
            self.keepRotated = keepRotated
            self.mirrorToOSLog = mirrorToOSLog
        }

        /// `~/Library/Logs/ToToDoDo`; `TOTODODO_LOG_DIR` overrides it. Test runs never write
        /// there (nor to the unified log): they get a temporary directory.
        public static var `default`: Config {
            let env = ProcessInfo.processInfo.environment
            if let d = env["TOTODODO_LOG_DIR"], !d.isEmpty {
                return Config(directory: URL(fileURLWithPath: d, isDirectory: true), mirrorToOSLog: !isTestRun)
            }
            if isTestRun {
                return Config(directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("totododo-test-logs-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true),
                              mirrorToOSLog: false)
            }
            return Config(directory: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/ToToDoDo", isDirectory: true))
        }

        /// Running under `swift test` (XCTest or swift-testing runner).
        public static var isTestRun: Bool {
            let p = ProcessInfo.processInfo
            let name = p.processName.lowercased()
            if name.contains("xctest") || name.contains("swiftpm-testing-helper") || name.hasSuffix("packagetests") { return true }
            if p.environment["XCTestConfigurationFilePath"] != nil || p.environment["XCTestBundlePath"] != nil { return true }
            return Bundle.allBundles.contains { $0.bundlePath.hasSuffix(".xctest") }
        }
    }

    private let queue = DispatchQueue(label: "totododo.log")
    private var config: Config
    private var handle: FileHandle?
    private var currentSize = 0
    private var _level: LogLevel = .debug
    private var secrets: [String] = []
    private var osLoggers: [LogCategory: Logger] = [:]

    public init(config: Config = .default) {
        self.config = config
    }

    public var directory: URL { queue.sync { config.directory } }
    public var fileURL: URL { directory.appendingPathComponent("app.jsonl") }
    public var agentRunsDirectory: URL { directory.appendingPathComponent("agent-runs", isDirectory: true) }

    public var level: LogLevel {
        get { queue.sync { _level } }
        set { queue.sync { _level = newValue } }
    }

    public func configure(_ c: Config) {
        queue.sync {
            try? handle?.close()
            handle = nil
            config = c
        }
    }

    /// Any registered value is replaced with `***` wherever it appears in a log line.
    public func registerSecret(_ s: String) {
        guard s.count >= 8 else { return }
        queue.sync { if !secrets.contains(s) { secrets.append(s) } }
    }

    public func debug(_ c: LogCategory, _ msg: String, _ fields: [String: LogValue] = [:], trace: String? = nil) {
        write(.debug, c, msg, fields, trace)
    }
    public func info(_ c: LogCategory, _ msg: String, _ fields: [String: LogValue] = [:], trace: String? = nil) {
        write(.info, c, msg, fields, trace)
    }
    public func warn(_ c: LogCategory, _ msg: String, _ fields: [String: LogValue] = [:], trace: String? = nil) {
        write(.warn, c, msg, fields, trace)
    }
    public func error(_ c: LogCategory, _ msg: String, _ fields: [String: LogValue] = [:], trace: String? = nil) {
        write(.error, c, msg, fields, trace)
    }

    public func write(_ lvl: LogLevel, _ cat: LogCategory, _ msg: String, _ fields: [String: LogValue], _ trace: String?) {
        let now = Date()
        queue.async { [self] in
            guard lvl >= _level else { return }
            let line = Self.encode(time: now, level: lvl, category: cat, message: msg, fields: fields, trace: trace, secrets: secrets)
            append(line)
            if config.mirrorToOSLog {
                let logger = osLoggers[cat] ?? {
                    let l = Logger(subsystem: "com.yuri-research-ai.totododo", category: cat.rawValue)
                    osLoggers[cat] = l
                    return l
                }()
                let text = Self.mask(msg, secrets: secrets)
                switch lvl {
                case .debug: logger.debug("\(text, privacy: .public)")
                case .info: logger.info("\(text, privacy: .public)")
                case .warn: logger.warning("\(text, privacy: .public)")
                case .error: logger.error("\(text, privacy: .public)")
                }
            }
        }
    }

    /// Blocks until queued lines are on disk. For tests and shutdown.
    public func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    // MARK: - Encoding

    static let sensitiveKeys: Set<String> = ["authorization", "token", "bearer", "password", "secret", "api_key", "apikey"]

    static func mask(_ s: String, secrets: [String]) -> String {
        var out = s
        for sec in secrets where out.contains(sec) {
            out = out.replacingOccurrences(of: sec, with: "***")
        }
        // Bearer tokens in free text, e.g. a dumped header.
        if let r = out.range(of: "Bearer ", options: .caseInsensitive) {
            let tail = out[r.upperBound...]
            let end = tail.firstIndex(where: { $0 == " " || $0 == "\"" || $0 == "\n" || $0 == "," }) ?? tail.endIndex
            if tail.startIndex != end { out.replaceSubrange(r.upperBound..<end, with: "***") }
        }
        return out
    }

    static func encode(time: Date, level: LogLevel, category: LogCategory, message: String, fields: [String: LogValue], trace: String?, secrets: [String]) -> String {
        var parts: [String] = []
        parts.append("\"time\":\(jsonString(isoFormatter.string(from: time)))")
        parts.append("\"level\":\"\(level.name)\"")
        parts.append("\"cat\":\"\(category.rawValue)\"")
        parts.append("\"msg\":\(jsonString(mask(message, secrets: secrets)))")
        if let trace { parts.append("\"trace_id\":\(jsonString(trace))") }
        for key in fields.keys.sorted() {
            let v = fields[key]!
            let encoded: String
            if sensitiveKeys.contains(key.lowercased()) {
                encoded = "\"***\""
            } else {
                switch v {
                case .string(let s): encoded = jsonString(mask(s, secrets: secrets))
                case .int(let i): encoded = String(i)
                case .double(let d): encoded = d.isFinite ? String(d) : "null"
                case .bool(let b): encoded = b ? "true" : "false"
                case .json(let j): encoded = mask(j, secrets: secrets)
                }
            }
            parts.append("\(jsonString(key)):\(encoded)")
        }
        return "{" + parts.joined(separator: ",") + "}\n"
    }

    nonisolated(unsafe) static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static func jsonString(_ s: String) -> String {
        var out = "\""
        out.reserveCapacity(s.utf8.count + 2)
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 {
                    out += String(format: "\\u%04x", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }

    // MARK: - File handling (queue only)

    private func append(_ line: String) {
        let data = Data(line.utf8)
        if handle == nil { openFile() }
        if currentSize + data.count > config.maxFileBytes {
            rotate()
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            currentSize += data.count
        } catch {
            self.handle = nil
        }
    }

    private func openFile() {
        let fm = FileManager.default
        try? fm.createDirectory(at: config.directory, withIntermediateDirectories: true)
        let url = config.directory.appendingPathComponent("app.jsonl")
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: url)
        currentSize = Int((try? handle?.seekToEnd()) ?? 0)
        pruneOld()
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let fm = FileManager.default
        let dir = config.directory
        for i in stride(from: config.keepRotated - 1, through: 1, by: -1) {
            let src = dir.appendingPathComponent("app.\(i).jsonl")
            let dst = dir.appendingPathComponent("app.\(i + 1).jsonl")
            if fm.fileExists(atPath: src.path) {
                try? fm.removeItem(at: dst)
                try? fm.moveItem(at: src, to: dst)
            }
        }
        let first = dir.appendingPathComponent("app.1.jsonl")
        try? fm.removeItem(at: first)
        try? fm.moveItem(at: dir.appendingPathComponent("app.jsonl"), to: first)
        openFile()
    }

    /// Deletes rotated app logs and agent-run logs older than `maxAgeDays`.
    private func pruneOld() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(config.maxAgeDays) * 86400)
        for dir in [config.directory, config.directory.appendingPathComponent("agent-runs")] {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for url in items where url.pathExtension == "jsonl" && url.lastPathComponent != "app.jsonl" {
                let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if m < cutoff { try? fm.removeItem(at: url) }
            }
        }
    }

    // MARK: - Agent run logs

    /// Opens `agent-runs/<id>.jsonl` for the raw event stream of one agent run.
    public func agentRunWriter(runID: String) -> AgentRunLogWriter {
        let dir = agentRunsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let secrets = queue.sync { self.secrets }
        return AgentRunLogWriter(url: dir.appendingPathComponent("\(runID).jsonl"), secrets: secrets)
    }
}

public final class AgentRunLogWriter: @unchecked Sendable {
    public let url: URL
    private let queue = DispatchQueue(label: "totododo.agentlog")
    private var handle: FileHandle?
    private let secrets: [String]

    init(url: URL, secrets: [String]) {
        self.url = url
        self.secrets = secrets
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try? FileHandle(forWritingTo: url)
    }

    /// Writes one raw line (already JSON or plain text) as a JSONL record.
    public func write(stream: String, line: String) {
        let now = Date()
        queue.async { [self] in
            let masked = Log.mask(line, secrets: secrets)
            let rec = "{\"time\":\(Log.jsonString(Log.isoFormatter.string(from: now))),\"stream\":\(Log.jsonString(stream)),\"line\":\(Log.jsonString(masked))}\n"
            try? handle?.write(contentsOf: Data(rec.utf8))
        }
    }

    public func close() {
        queue.sync { try? handle?.close(); handle = nil }
    }
}

/// Short random identifier that ties a UI action, outbox rows, an agent run
/// and its MCP calls together.
public enum Trace {
    public static func new() -> String {
        String(ULID.make().suffix(12)).lowercased()
    }
}

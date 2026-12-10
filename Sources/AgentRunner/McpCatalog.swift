import Combine
import Core
import Foundation
import MCPServer

public struct McpServerEntry: Codable, Equatable, Identifiable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable {
        /// `claude mcp list` skips health checks for stdio servers in an untrusted
        /// folder ("Not checked"); they still load in agent runs, so they are usable.
        case connected, notChecked = "not_checked", needsAuth = "needs_auth", failed, unknown

        public var usable: Bool { self == .connected || self == .notChecked }
    }

    public var name: String
    public var status: Status
    public var id: String { name }

    public init(name: String, status: Status) {
        self.name = name
        self.status = status
    }

    /// Claude Code's tool prefix for this server: `mcp__<name with non [A-Za-z0-9_-] → _>__`.
    public var toolPrefix: String {
        "mcp__" + String(name.map { $0.isLetter && $0.isASCII || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" }) + "__"
    }
}

/// How a server is synced and which tasks belong to it.
public enum ServerRecipe: Equatable, Sendable {
    case youtrack, slack, google, generic

    public static func of(_ server: String) -> ServerRecipe {
        let n = server.lowercased()
        if n.contains("youtrack") { return .youtrack }
        if n.contains("slack") { return .slack }
        if n.contains("google") || n.contains("gdrive") || n.contains("drive") { return .google }
        return .generic
    }

    /// External id prefix for tasks imported by the generic recipe.
    public static func prefix(_ server: String) -> String { "mcp:\(server):" }

    public static func owns(server: String, link: TaskLink) -> Bool {
        switch of(server) {
        case .youtrack: link.source == .youtrack
        case .slack: link.source == .slack
        case .google: link.source == .gdoc || link.source == .gsheet
        case .generic: link.source == .other && link.externalID.hasPrefix(prefix(server))
        }
    }

    public static func prompt(for server: McpServerEntry) -> String {
        let scope = "\n\nUse the tools of the MCP server `\(server.name)` (tool names start with `\(server.toolPrefix)`).\n"
        switch of(server.name) {
        case .youtrack: return AgentPrompts.syncYouTrack.text + scope
        case .slack: return AgentPrompts.syncSlack.text + scope
        case .google: return AgentPrompts.syncGoogle.text + scope
        case .generic: return AgentPrompts.syncServer(name: server.name, toolPrefix: server.toolPrefix).text
        }
    }
}

/// The MCP servers the default harness can use, from `claude mcp list`
/// (names and status only; the rest of each line may contain URLs or secrets
/// and is never stored or logged).
@MainActor
public final class McpCatalog: ObservableObject {
    @Published public private(set) var servers: [McpServerEntry]
    @Published public private(set) var refreshing = false
    @Published public private(set) var lastRefresh: Date?
    @Published public private(set) var error: String?

    static let cacheKey = "mcpCatalog"
    /// Our own server is not a source.
    nonisolated static let ignored: Set<String> = ["totododo"]

    public init() {
        if let d = UserDefaults.standard.data(forKey: Self.cacheKey), let s = try? JSONDecoder().decode([McpServerEntry].self, from: d) {
            servers = s
        } else {
            servers = []
        }
    }

    /// Servers a sync can use.
    public var connected: [McpServerEntry] { servers.filter(\.status.usable) }

    public func server(_ name: String) -> McpServerEntry? { servers.first { $0.name == name } }

    /// Parses `claude mcp list` output.
    public nonisolated static func parse(_ output: String) -> [McpServerEntry] {
        var out: [McpServerEntry] = []
        for line in output.split(separator: "\n").map(String.init) {
            guard let r = line.range(of: ": ") else { continue }
            let name = String(line[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !ignored.contains(name), let dash = line.range(of: " - ", options: .backwards) else { continue }
            let tail = line[dash.upperBound...].lowercased()
            let status: McpServerEntry.Status
            if tail.contains("not checked") { status = .notChecked }
            else if tail.contains("connected") && !tail.contains("failed") { status = .connected }
            else if tail.contains("auth") { status = .needsAuth }
            else if tail.contains("fail") || tail.contains("error") { status = .failed }
            else { status = .unknown }
            out.append(McpServerEntry(name: name, status: status))
        }
        return out
    }

    public func refresh(profile: HarnessProfile?) {
        guard !refreshing else { return }
        guard let profile, profile.kind == .claudeCode else {
            error = "Server discovery works with a Claude Code profile."
            return
        }
        refreshing = true
        let words = ExecutableResolver.split(profile.command)
        // Same folder as agent runs: Claude Code adds local/project-scope servers for it.
        let workdir = profile.workingDirectory.isEmpty
            ? AppPaths.dataDirectory.appendingPathComponent("agent-workdir", isDirectory: true)
            : URL(fileURLWithPath: (profile.workingDirectory as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)
        Task.detached {
            let result = Self.run(words: words, cwd: workdir)
            await MainActor.run {
                self.refreshing = false
                switch result {
                case .success(let list):
                    self.servers = list
                    self.lastRefresh = Date()
                    self.error = nil
                    UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: Self.cacheKey)
                    Log.shared.info(.agent, "mcp catalog", ["servers": .string(list.map { "\($0.name)=\($0.status.rawValue)" }.joined(separator: ", "))])
                case .failure(let e):
                    self.error = "\(e)"
                    Log.shared.warn(.agent, "mcp catalog failed", ["error": .string("\(e)")])
                }
            }
        }
    }

    nonisolated static func run(words: [String], cwd: URL) -> Result<[McpServerEntry], Error> {
        guard let first = words.first, let exe = ExecutableResolver.resolve(first) else {
            return .failure(DriverError.notFound(words.first ?? "claude"))
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = Array(words.dropFirst()) + ["mcp", "list"]
        p.currentDirectoryURL = cwd
        p.environment = Drivers.cleanEnvironment()
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return .failure(error) }
        // Health checks can take a while; read before waiting to avoid a full pipe.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let list = parse(String(decoding: data, as: UTF8.self))
        if list.isEmpty, p.terminationStatus != 0 { return .failure(DriverError.protocolError("claude mcp list exited with \(p.terminationStatus)")) }
        return .success(list)
    }
}

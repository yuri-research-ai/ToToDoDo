import Core
import Foundation

public enum HarnessKind: String, Codable, CaseIterable, Sendable {
    /// `claude -p … --output-format stream-json`, permissions via an MCP tool.
    case claudeCode
    /// Agent Client Protocol over stdio (`opencode acp`, …).
    case acp
    /// Any command; the prompt is the last argument; plain text log; fixed permissions.
    case custom

    public var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .acp: "ACP (opencode и др.)"
        case .custom: "Произвольная команда"
        }
    }
}

public struct HarnessProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: HarnessKind
    /// Executable and fixed arguments, e.g. `claude`, `opencode acp`, `my-agent --flag`.
    public var command: String
    /// Empty: a private empty directory, so no project CLAUDE.md or settings leak in.
    public var workingDirectory: String
    /// Tool rules that run without asking. Grows with "Always allow"; revocable in settings.
    public var allowedTools: [String]
    public var model: String
    public var timeoutMinutes: Int
    /// Unanswered permission requests are denied after this many seconds.
    public var permissionTimeoutSeconds: Int

    public init(id: String = ULID.make(), name: String, kind: HarnessKind, command: String, workingDirectory: String = "",
                allowedTools: [String], model: String = "", timeoutMinutes: Int = 15, permissionTimeoutSeconds: Int = 180) {
        self.id = id
        self.name = name
        self.kind = kind
        self.command = command
        self.workingDirectory = workingDirectory
        self.allowedTools = allowedTools
        self.model = model
        self.timeoutMinutes = timeoutMinutes
        self.permissionTimeoutSeconds = permissionTimeoutSeconds
    }

    public static let claudeDefault = HarnessProfile(id: "claude", name: "Claude Code", kind: .claudeCode, command: "claude",
                                                     allowedTools: ["mcp__totododo"])
    public static let opencodeDefault = HarnessProfile(id: "opencode", name: "opencode", kind: .acp, command: "opencode acp",
                                                       allowedTools: ["totododo_*"])

    /// Does a rule list allow this call? Rules: exact tool name, MCP server prefix
    /// (`mcp__server`), trailing `*` wildcard, or `Tool(argument prefix)`.
    public static func matches(rules: [String], tool: String, argument: String?) -> Bool {
        for r in rules {
            if r == tool { return true }
            if r.hasPrefix("mcp__"), !r.dropFirst(5).contains("__"), tool.hasPrefix(r + "__") { return true }
            if r.hasSuffix("*"), tool.hasPrefix(String(r.dropLast())) { return true }
            if let open = r.firstIndex(of: "("), r.hasSuffix(")") {
                let name = String(r[..<open])
                var pattern = String(r[r.index(after: open)..<r.index(before: r.endIndex)])
                guard name == tool, let argument else { continue }
                if pattern.hasSuffix(":*") || pattern.hasSuffix("*") {
                    pattern = String(pattern.dropLast(pattern.hasSuffix(":*") ? 2 : 1))
                    if argument.hasPrefix(pattern) { return true }
                } else if argument == pattern {
                    return true
                }
            }
        }
        return false
    }

    /// The narrowest rule that allows this call again.
    public static func rule(tool: String, argument: String?) -> String {
        if tool == "Bash", let a = argument, !a.isEmpty { return "Bash(\(a))" }
        return tool
    }
}

/// Profiles persisted as JSON in the data directory.
public final class ProfileStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var cache: [HarnessProfile]?

    public init(url: URL) { self.url = url }

    public func all() -> [HarnessProfile] {
        lock.withLock {
            if let cache { return cache }
            var list = (try? JSONDecoder().decode([HarnessProfile].self, from: Data(contentsOf: url))) ?? []
            if list.isEmpty { list = [.claudeDefault, .opencodeDefault] }
            cache = list
            return list
        }
    }

    public func get(_ id: String) -> HarnessProfile? { all().first { $0.id == id } }

    public func save(_ p: HarnessProfile) {
        var list = all()
        if let i = list.firstIndex(where: { $0.id == p.id }) { list[i] = p } else { list.append(p) }
        write(list)
        Log.shared.info(.permission, "profile saved", ["profile": .string(p.id), "allowed": .string(p.allowedTools.joined(separator: ","))])
    }

    public func remove(_ id: String) {
        write(all().filter { $0.id != id })
    }

    public func allowAlways(profile id: String, rule: String) {
        guard var p = get(id), !p.allowedTools.contains(rule) else { return }
        p.allowedTools.append(rule)
        save(p)
        Log.shared.info(.permission, "rule added", ["profile": .string(id), "rule": .string(rule)])
    }

    public func revoke(profile id: String, rule: String) {
        guard var p = get(id) else { return }
        p.allowedTools.removeAll { $0 == rule }
        save(p)
        Log.shared.info(.permission, "rule revoked", ["profile": .string(id), "rule": .string(rule)])
    }

    private func write(_ list: [HarnessProfile]) {
        lock.withLock {
            cache = list
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let d = try? e.encode(list) {
                FileManager.default.createFile(atPath: url.path, contents: d, attributes: [.posixPermissions: 0o600])
            }
        }
    }
}

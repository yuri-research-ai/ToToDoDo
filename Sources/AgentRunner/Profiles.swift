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
        case .acp: "ACP (opencode etc.)"
        case .custom: "Custom command"
        }
    }
}

/// How much the agent may do without asking.
public enum ApprovalMode: String, Codable, CaseIterable, Sendable {
    /// Everything outside the allowed rules is asked.
    case ask
    /// Reads (MCP get/list/search…, read-only shell, file reads) run without asking; secrets paths are still asked.
    case autoReads
    /// Claude Code's own auto mode decides (like the console); ToToDoDo is asked only when it escalates.
    case claudeAuto

    public var title: String {
        switch self {
        case .ask: "Ask for everything"
        case .autoReads: "Auto-approve reads"
        case .claudeAuto: "Claude auto mode (like the console)"
        }
    }
}

public struct HarnessProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: HarnessKind
    /// Executable and fixed arguments, e.g. `claude`, `opencode acp`, `my-agent --flag`.
    public var command: String
    /// Empty: the agent folder (`~/totododo-agent`, see `AgentFolder`).
    public var workingDirectory: String
    /// Tool rules that run without asking. Grows with "Always allow"; revocable in settings.
    public var allowedTools: [String]
    public var model: String
    public var timeoutMinutes: Int
    /// Unanswered permission requests are denied after this many seconds.
    public var permissionTimeoutSeconds: Int
    public var approval: ApprovalMode

    public init(id: String = ULID.make(), name: String, kind: HarnessKind, command: String, workingDirectory: String = "",
                allowedTools: [String], model: String = "", timeoutMinutes: Int = 15, permissionTimeoutSeconds: Int = 180,
                approval: ApprovalMode = .autoReads) {
        self.approval = approval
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

    /// Profiles saved before `approval` existed load with the default mode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(HarnessKind.self, forKey: .kind)
        command = try c.decode(String.self, forKey: .command)
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory) ?? ""
        allowedTools = try c.decodeIfPresent([String].self, forKey: .allowedTools) ?? []
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        timeoutMinutes = try c.decodeIfPresent(Int.self, forKey: .timeoutMinutes) ?? 15
        permissionTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .permissionTimeoutSeconds) ?? 180
        approval = try c.decodeIfPresent(ApprovalMode.self, forKey: .approval) ?? .autoReads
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
                    // A prefix must not let anything be chained after it.
                    if tool == "Bash", isCompound(argument) { continue }
                    if argument.hasPrefix(pattern) { return true }
                } else if argument == pattern {
                    return true
                }
            }
        }
        return false
    }

    /// The rule "Always allow" saves: for a simple shell command its command and
    /// subcommand (`Bash(git log:*)`), for a chained one the exact text.
    public static func rule(tool: String, argument: String?) -> String {
        if tool == "Bash", let a = argument?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty {
            if isCompound(a) { return "Bash(\(a))" }
            let words = a.split(separator: " ").map(String.init)
            if exactOnly.contains(words[0]) || (words[0] == "git" && words.count > 1 && exactOnlyGit.contains(words[1])) {
                return "Bash(\(a))"
            }
            var head = [words[0]]
            if words.count > 1, let w = words.dropFirst().first, w.range(of: #"^[a-z][a-z0-9-]*$"#, options: .regularExpression) != nil {
                head.append(w)
            }
            return "Bash(\(head.joined(separator: " ")):*)"
        }
        return tool
    }

    /// Commands whose prefix would allow too much: "Always allow" saves the exact text.
    static let exactOnly: Set<String> = [
        "rm", "rmdir", "mv", "cp", "dd", "chmod", "chown", "kill", "killall", "pkill", "sudo", "su", "curl", "wget", "ssh", "scp",
        "rsync", "nc", "ncat", "python", "python3", "node", "ruby", "perl", "sh", "bash", "zsh", "eval", "exec", "xargs", "env",
        "open", "osascript", "security", "launchctl", "defaults", "npm", "npx", "pip", "pip3", "uv", "uvx", "brew", "docker", "kubectl",
        "gh", "glab", "swift", "make", "crontab",
    ]
    static let exactOnlyGit: Set<String> = ["push", "reset", "clean", "rebase", "checkout", "restore", "rm", "config", "filter-branch", "gc", "stash"]

    /// Chains, pipes, substitutions and redirections.
    public static func isCompound(_ cmd: String) -> Bool {
        ["&&", "||", ";", "|", "\n", "`", "$(", ">", "<", "&"].contains { cmd.contains($0) }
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
        guard var p = get(id) else { return }
        mirror(p) { ClaudeFolderSettings.add(rule, in: $0) }
        guard !p.allowedTools.contains(rule) else { return }
        p.allowedTools.append(rule)
        save(p)
        Log.shared.info(.permission, "rule added", ["profile": .string(id), "rule": .string(rule)])
    }

    public func revoke(profile id: String, rule: String) {
        guard var p = get(id) else { return }
        p.allowedTools.removeAll { $0 == rule }
        save(p)
        mirror(p) { ClaudeFolderSettings.remove(rule, in: $0) }
        Log.shared.info(.permission, "rule revoked", ["profile": .string(id), "rule": .string(rule)])
    }

    /// Claude Code profiles in the agent folder keep their rules in its
    /// `.claude/settings.local.json` too (never in a folder the user picked).
    private func mirror(_ p: HarnessProfile, _ f: (URL) -> Void) {
        guard p.kind == .claudeCode, p.workingDirectory.isEmpty else { return }
        f(AgentFolder.ensureDefault())
    }

    /// Copies existing rules of Claude Code profiles into the agent folder settings.
    public func syncFolderRules() {
        for p in all() { mirror(p) { dir in p.allowedTools.forEach { ClaudeFolderSettings.add($0, in: dir) } } }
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

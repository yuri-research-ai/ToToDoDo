import Core
import Foundation

/// The agents' default working directory, `~/totododo-agent`. Claude Code reads its
/// `CLAUDE.md` and `.claude/settings.local.json`, so "Always allow" rules saved there
/// also apply when the user runs `claude` in that folder.
public enum AgentFolder {
    /// `TOTODODO_AGENT_DIR` overrides; with `TOTODODO_DATA_DIR` (tests, sandboxes) it lives
    /// inside that data dir; test runs never create it in the home folder.
    public static var defaultURL: URL {
        let env = ProcessInfo.processInfo.environment
        if let d = env["TOTODODO_AGENT_DIR"], !d.isEmpty { return URL(fileURLWithPath: (d as NSString).expandingTildeInPath, isDirectory: true) }
        if env["TOTODODO_DATA_DIR"] != nil || Log.Config.isTestRun {
            return AppPaths.dataDirectory.appendingPathComponent("agent-workdir", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("totododo-agent", isDirectory: true)
    }

    public static var displayPath: String { (defaultURL.path as NSString).abbreviatingWithTildeInPath }

    /// The folder a profile runs in: its own setting or the default.
    public static func resolve(_ workingDirectory: String) -> URL {
        if workingDirectory.isEmpty { return ensureDefault() }
        return URL(fileURLWithPath: (workingDirectory as NSString).expandingTildeInPath, isDirectory: true)
    }

    static let readme = """
    # ToToDoDo agent folder

    ToToDoDo starts its agents (sync, delegated tasks, minutes) in this folder.

    - Instructions you add to this file apply to every agent run.
    - `.claude/settings.local.json` holds the "Always allow" rules you gave in ToToDoDo; \
    they also apply when you run `claude` here.
    - Agents may keep scratch files here. Nothing in this folder is synced anywhere.
    """

    @discardableResult
    public static func ensureDefault() -> URL {
        let u = defaultURL
        let fm = FileManager.default
        try? fm.createDirectory(at: u.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)
        let md = u.appendingPathComponent("CLAUDE.md")
        if !fm.fileExists(atPath: md.path) {
            try? readme.write(to: md, atomically: true, encoding: .utf8)
            Log.shared.info(.agent, "agent folder created", ["path": .string(u.path)])
        }
        return u
    }
}

/// `permissions.allow` in a folder's `.claude/settings.local.json` (other keys are kept).
public enum ClaudeFolderSettings {
    static func url(_ dir: URL) -> URL { dir.appendingPathComponent(".claude/settings.local.json") }

    public static func allowRules(in dir: URL) -> [String] {
        guard let d = try? Data(contentsOf: url(dir)), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let p = o["permissions"] as? [String: Any], let a = p["allow"] as? [String] else { return [] }
        return a
    }

    public static func add(_ rule: String, in dir: URL) { edit(dir) { if !$0.contains(rule) { $0.append(rule) } } }
    public static func remove(_ rule: String, in dir: URL) { edit(dir) { $0.removeAll { $0 == rule } } }

    static func edit(_ dir: URL, _ change: (inout [String]) -> Void) {
        let file = url(dir)
        var root: [String: Any] = [:]
        if let d = try? Data(contentsOf: file) {
            guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                Log.shared.warn(.permission, "folder settings unreadable, left as is", ["file": .string(file.path)])
                return
            }
            root = o
        }
        var perms = root["permissions"] as? [String: Any] ?? [:]
        var allow = perms["allow"] as? [String] ?? []
        let before = allow
        change(&allow)
        guard allow != before else { return }
        perms["allow"] = allow
        root["permissions"] = perms
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? d.write(to: file, options: .atomic)
            Log.shared.info(.permission, "folder settings updated", ["file": .string(file.path), "rules": .int(allow.count)])
        }
    }
}

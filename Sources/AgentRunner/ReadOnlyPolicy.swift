import Foundation

/// Decides whether a tool call only reads, so the "Auto-approve reads" mode can
/// answer it without asking. Conservative: anything it cannot classify is asked.
public enum ReadOnlyPolicy {
    /// Paths that may hold secrets: always asked, even for a plain read.
    static let sensitive: [String] = [
        ".env", ".pem", ".key", ".p12", ".pfx", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", ".ssh/",
        ".aws/", "gcloud", "credentials", "secrets/", "private/", "wireguard", "wg0", ".netrc", "keychain",
        "mcp-token", "password", "token",
    ]

    static let readTools: Set<String> = ["Read", "Glob", "Grep", "LS", "NotebookRead", "WebSearch", "TodoWrite"]

    static let readVerbs: Set<String> = [
        "get", "list", "search", "read", "find", "fetch", "describe", "show", "lookup", "view", "count", "resolve", "help", "available",
    ]

    static let readCommands: Set<String> = [
        "ls", "pwd", "cd", "echo", "printf", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "rg", "find", "sort", "uniq",
        "cut", "tr", "jq", "which", "type", "file", "stat", "du", "df", "date", "basename", "dirname", "realpath", "tree", "true",
        "column", "diff", "cmp", "sed", "nl", "test", "[",
    ]

    static let gitRead: Set<String> = ["status", "log", "diff", "show", "rev-parse", "ls-files", "blame", "describe", "shortlog"]
    /// Git subcommands that only list when given no positional arguments.
    static let gitListOnly: Set<String> = ["branch", "tag", "remote"]

    public static func isReadOnly(tool: String, argument: String?) -> Bool {
        if let a = argument, touchesSensitive(a) { return false }
        if readTools.contains(tool) { return true }
        if tool == "Bash" { return argument.map(isReadOnlyShell) ?? false }
        if tool.hasPrefix("mcp__") { return isReadOnlyMCP(tool) }
        return false
    }

    static func touchesSensitive(_ s: String) -> Bool {
        // macOS temp dirs live under /private; that is not a secrets folder.
        let l = s.lowercased().replacingOccurrences(of: "/private/tmp/", with: "/tmp/").replacingOccurrences(of: "/private/var/", with: "/var/")
        return sensitive.contains { l.contains($0) }
    }

    /// `mcp__server__get_issue` → verb `get`. A leading word equal to the server
    /// name is skipped (`mcp__nebius__nebius_cli_help` → `cli`, `help`).
    static func isReadOnlyMCP(_ tool: String) -> Bool {
        let parts = tool.components(separatedBy: "__")
        guard parts.count >= 3, let name = parts.last else { return false }
        var words = name.lowercased().split(separator: "_").map(String.init)
        let server = parts[1].lowercased()
        if let f = words.first, server.hasSuffix(f) || f == server { words.removeFirst() }
        guard let verb = words.first else { return false }
        if readVerbs.contains(verb) { return true }
        // `cli_help`, `available_services`
        return words.count >= 2 && verb == "cli" && words[1] == "help"
    }

    /// Every command of a pipeline / `&&` chain must be a known read-only command.
    static func isReadOnlyShell(_ cmd: String) -> Bool {
        if cmd.contains("`") || cmd.contains("$(") || cmd.contains("<(") || cmd.contains(">(") { return false }
        var s = cmd
        for r in ["2>/dev/null", "2>&1", ">/dev/null", "&>/dev/null", "1>/dev/null"] { s = s.replacingOccurrences(of: r, with: " ") }
        if s.contains(">") { return false }
        var segments = [s]
        for sep in ["&&", "||", ";", "|", "\n"] { segments = segments.flatMap { $0.components(separatedBy: sep) } }
        for seg in segments {
            var words = seg.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // Leading VAR=value assignments.
            while let w = words.first, w.range(of: #"^[A-Za-z_][A-Za-z0-9_]*=[^\s]*$"#, options: .regularExpression) != nil { words.removeFirst() }
            guard let c = words.first else { continue }
            let args = Array(words.dropFirst())
            switch c {
            case "git":
                var rest = args
                while let f = rest.first, f == "-C" || f.hasPrefix("--no-pager") || f == "--no-pager" {
                    rest.removeFirst(f == "-C" ? min(2, rest.count) : 1)
                }
                guard let sub = rest.first else { return false }
                if gitRead.contains(sub) { continue }
                if gitListOnly.contains(sub), rest.dropFirst().allSatisfy({ $0.hasPrefix("-") || $0 == "show" }),
                   !rest.contains(where: { ["-d", "-D", "-m", "-M", "--delete", "--move", "-f", "--force"].contains($0) }) { continue }
                return false
            case "find":
                if args.contains(where: { ["-exec", "-execdir", "-delete", "-ok", "-okdir", "-fprint", "-fprintf", "-fls"].contains($0) }) { return false }
            case "sed":
                // Only printing line ranges or plain substitutions; sed scripts can write files (w) or run commands (e).
                if args.contains(where: { $0.hasPrefix("-i") || $0 == "--in-place" }) { return false }
                guard let script = args.first(where: { !$0.hasPrefix("-") })?.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")),
                      script.range(of: #"^([0-9,$;p]+|s/[^/]*/[^/]*/g?)$"#, options: .regularExpression) != nil else { return false }
            default:
                guard readCommands.contains(c) else { return false }
            }
        }
        return true
    }
}

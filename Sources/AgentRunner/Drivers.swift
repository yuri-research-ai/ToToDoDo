import Core
import Foundation
import MCPServer

/// Everything a driver needs for one run.
public struct RunContext: Sendable {
    public var runID: String
    public var traceID: String
    public var profile: HarnessProfile
    public var prompt: String
    public var workingDirectory: URL
    public var bridgeExecutable: String
    public var mcpConfigURL: URL
    public var environment: [String: String]
    public var log: AgentRunLogWriter
    public var broker: PermissionBroker
    public var emit: @Sendable (AgentStep) -> Void
    public var onProcess: @Sendable (LineProcess) -> Void

    /// Env passed to the stdio bridge so its MCP calls carry the run and trace ids.
    public var bridgeEnv: [String: String] {
        var e = ["TOTODODO_RUN": runID, "TOTODODO_TRACE": traceID, "TOTODODO_AGENT": profile.name]
        if let d = ProcessInfo.processInfo.environment["TOTODODO_DATA_DIR"] { e["TOTODODO_DATA_DIR"] = d }
        return e
    }
}

public struct DriverOutcome: Sendable {
    public var exitCode: Int32
    public var result: HarnessResult?
    public var commandLine: String
}

public enum DriverError: Error, CustomStringConvertible {
    case notFound(String)
    case protocolError(String)

    public var description: String {
        switch self {
        case .notFound(let s): "Executable “\(s)” not found. Set the full path in the profile."
        case .protocolError(let s): "Protocol error: \(s)"
        }
    }
}

public protocol HarnessDriver: Sendable {
    func run(_ ctx: RunContext) async throws -> DriverOutcome
}

public enum Drivers {
    public static func make(_ kind: HarnessKind) -> HarnessDriver {
        switch kind {
        case .claudeCode: ClaudeCodeDriver()
        case .acp: ACPDriver()
        case .custom: CustomDriver()
        }
    }

    /// A clean environment for harnesses: only what a login session would have.
    /// Inheriting ours leaks e.g. CLAUDECODE / CLAUDE_CODE_* markers (when the app was
    /// started from a terminal inside Claude Code), which hides the user's MCP servers.
    public static func cleanEnvironment(from env: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let keep = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING",
                    "SSH_AUTH_SOCK", "TOTODODO_DATA_DIR"]
        var out: [String: String] = [:]
        for k in keep { if let v = env[k] { out[k] = v } }
        out["PATH"] = ExecutableResolver.searchPath
        return out
    }

    static func spawn(_ ctx: RunContext, words: [String], extraArgs: [String], interactive: Bool) throws -> LineProcess {
        guard let first = words.first, let exe = ExecutableResolver.resolve(first) else {
            throw DriverError.notFound(words.first ?? "")
        }
        var env = ctx.environment
        env["PATH"] = ExecutableResolver.searchPath
        let p = LineProcess(executable: exe, arguments: Array(words.dropFirst()) + extraArgs, workingDirectory: ctx.workingDirectory,
                            environment: env, interactiveStdin: interactive)
        return p
    }

    static func commandLine(_ p: LineProcess, hidePromptAt index: Int? = nil) -> String {
        var args = p.arguments
        if let i = index, i < args.count { args[i] = "<prompt \(args[i].count) chars>" }
        return ([p.executable] + args).map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
    }
}

// MARK: - Claude Code

public struct ClaudeCodeDriver: HarnessDriver {
    public static let permissionTool = "mcp__totododo__permission_prompt"

    public init() {}

    public static func mcpConfig(_ ctx: RunContext) -> JSONValue {
        let env = JSONValue.object(ctx.bridgeEnv.mapValues(JSONValue.string))
        return ["mcpServers": ["totododo": ["type": "stdio", "command": .string(ctx.bridgeExecutable), "args": ["mcp-stdio"], "env": env]]]
    }

    public static func arguments(_ ctx: RunContext) -> [String] {
        var a = ["-p", ctx.prompt, "--output-format", "stream-json", "--verbose",
                 "--mcp-config", ctx.mcpConfigURL.path,
                 // The profile decides what runs without asking: override a user-level
                 // "auto"/"bypass" default mode and switch off user hooks (a
                 // PermissionRequest hook could answer for the user). User settings stay
                 // loaded so the user's MCP servers (YouTrack etc.) are available.
                 "--permission-mode", ctx.profile.approval == .claudeAuto ? "auto" : "default",
                 "--settings", #"{"disableAllHooks":true}"#,
                 "--permission-prompt-tool", permissionTool]
        if !ctx.profile.model.isEmpty { a += ["--model", ctx.profile.model] }
        // Variadic option last so it cannot swallow anything else.
        let rules = Array(Set(ctx.profile.allowedTools + [permissionTool])).sorted()
        a += ["--allowedTools"] + rules
        return a
    }

    public func run(_ ctx: RunContext) async throws -> DriverOutcome {
        try Self.mcpConfig(ctx).encoded(pretty: true).write(to: ctx.mcpConfigURL)
        let words = ExecutableResolver.split(ctx.profile.command)
        let p = try Drivers.spawn(ctx, words: words, extraArgs: Self.arguments(ctx), interactive: false)
        let cmd = Drivers.commandLine(p, hidePromptAt: words.count) // the prompt follows "-p"
        let parser = ClaudeStreamParser()
        final class R: @unchecked Sendable { var result: HarnessResult? }
        let r = R()
        p.onStdout = { line in
            ctx.log.write(stream: "stdout", line: line)
            let (steps, res) = parser.parse(line)
            steps.forEach(ctx.emit)
            if let res { r.result = res }
        }
        p.onStderr = { line in
            ctx.log.write(stream: "stderr", line: line)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                ctx.emit(AgentStep(kind: .info, title: short(line, 200), detail: line))
            }
        }
        Log.shared.info(.agent, "spawn", ["cmd": .string(cmd), "cwd": .string(ctx.workingDirectory.path), "run": .string(ctx.runID)], trace: ctx.traceID)
        try p.start()
        ctx.onProcess(p)
        let code = await p.wait()
        return DriverOutcome(exitCode: code, result: r.result, commandLine: cmd)
    }
}

// MARK: - Custom command

public struct CustomDriver: HarnessDriver {
    public init() {}

    public func run(_ ctx: RunContext) async throws -> DriverOutcome {
        var c = ctx
        for (k, v) in c.bridgeEnv { c.environment[k] = v }
        let ctx = c
        let words = ExecutableResolver.split(ctx.profile.command)
        let p = try Drivers.spawn(ctx, words: words, extraArgs: [ctx.prompt], interactive: false)
        let cmd = Drivers.commandLine(p, hidePromptAt: words.count - 1)
        p.onStdout = { line in
            ctx.log.write(stream: "stdout", line: line)
            if !line.isEmpty { ctx.emit(AgentStep(kind: .text, title: short(line, 300), detail: line)) }
        }
        p.onStderr = { line in
            ctx.log.write(stream: "stderr", line: line)
            if !line.isEmpty { ctx.emit(AgentStep(kind: .info, title: short(line, 300), detail: line)) }
        }
        Log.shared.info(.agent, "spawn", ["cmd": .string(cmd), "cwd": .string(ctx.workingDirectory.path), "run": .string(ctx.runID)], trace: ctx.traceID)
        try p.start()
        ctx.onProcess(p)
        let code = await p.wait()
        return DriverOutcome(exitCode: code, result: nil, commandLine: cmd)
    }
}

// MARK: - ACP

/// Agent Client Protocol client: initialize → session/new (with our MCP server)
/// → session/prompt; streams session/update and answers session/request_permission.
public struct ACPDriver: HarnessDriver {
    public init() {}

    final class State: @unchecked Sendable {
        let lock = NSLock()
        var nextID = 1
        var waiters: [Int: CheckedContinuation<JSONValue, Error>] = [:]
        var textBuf = ""
        var thoughtBuf = ""
        var tools: [String: String] = [:] // toolCallId -> title
        weak var process: LineProcess?

        func id() -> Int { lock.withLock { defer { nextID += 1 }; return nextID } }
    }

    static func send(_ s: State, _ msg: JSONValue, log: AgentRunLogWriter) {
        let line = msg.encodedString()
        log.write(stream: "stdin", line: line)
        s.process?.write(line)
    }

    static func request(_ s: State, _ method: String, _ params: JSONValue, log: AgentRunLogWriter) async throws -> JSONValue {
        let id = s.id()
        return try await withCheckedThrowingContinuation { c in
            s.lock.withLock { s.waiters[id] = c }
            send(s, ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params], log: log)
        }
    }

    static func flushText(_ s: State, _ ctx: RunContext) {
        let (t, th) = s.lock.withLock { () -> (String, String) in
            defer { s.textBuf = ""; s.thoughtBuf = "" }
            return (s.textBuf, s.thoughtBuf)
        }
        if !th.isEmpty { ctx.emit(AgentStep(kind: .thinking, title: short(th, 160), detail: th)) }
        if !t.isEmpty { ctx.emit(AgentStep(kind: .text, title: short(t, 400), detail: t)) }
    }

    static func handleUpdate(_ s: State, _ u: JSONValue, _ ctx: RunContext) {
        switch u["sessionUpdate"]?.string {
        case "agent_message_chunk":
            if let t = u["content"]?["text"]?.string { s.lock.withLock { s.textBuf += t } }
        case "agent_thought_chunk":
            if let t = u["content"]?["text"]?.string { s.lock.withLock { s.thoughtBuf += t } }
        case "tool_call":
            flushText(s, ctx)
            let id = u["toolCallId"]?.string ?? ""
            let title = u["title"]?.string ?? u["kind"]?.string ?? "tool"
            s.lock.withLock { s.tools[id] = title }
            ctx.emit(AgentStep(kind: .toolCall, title: title, detail: (u["rawInput"] ?? [:]).encodedString(pretty: true), toolUseID: id))
        case "tool_call_update":
            let id = u["toolCallId"]?.string ?? ""
            let status = u["status"]?.string ?? ""
            guard status == "completed" || status == "failed" else { return }
            flushText(s, ctx)
            var text = ""
            for c in u["content"]?.array ?? [] {
                if let t = c["content"]?["text"]?.string { text += t }
            }
            if text.isEmpty, let raw = u["rawOutput"] { text = raw.string ?? raw.encodedString() }
            let title = s.lock.withLock { s.tools[id] } ?? ""
            ctx.emit(AgentStep(kind: .toolResult, title: status == "failed" ? "Error: \(short(text, 200))" : (text.isEmpty ? title : short(text, 200)),
                               detail: text, toolUseID: id, isError: status == "failed"))
        case "plan":
            flushText(s, ctx)
            let entries = u["entries"]?.array?.compactMap { $0["content"]?.string } ?? []
            if !entries.isEmpty { ctx.emit(AgentStep(kind: .info, title: "Plan: \(entries.count) steps", detail: entries.joined(separator: "\n"))) }
        default:
            break
        }
    }

    static func handlePermission(_ s: State, id: JSONValue, params: JSONValue, _ ctx: RunContext) async {
        flushText(s, ctx)
        let tc = params["toolCall"] ?? [:]
        let title = tc["title"]?.string ?? tc["kind"]?.string ?? "tool"
        let input = tc["rawInput"] ?? [:]
        let options = params["options"]?.array ?? []
        func option(_ kinds: [String]) -> String? {
            for k in kinds { if let o = options.first(where: { $0["kind"]?.string == k }) { return o["optionId"]?.string } }
            return nil
        }
        ctx.emit(AgentStep(kind: .permission, title: "Permission request: \(title)", detail: input.encodedString(pretty: true)))
        let d = await ctx.broker.request(runID: ctx.runID, tool: title, input: input, trace: ctx.traceID)
        let chosen: String?
        switch d {
        case .allowAlways: chosen = option(["allow_always", "allow_once"])
        case .allowOnce: chosen = option(["allow_once", "allow_always"])
        case .deny, .timeout: chosen = option(["reject_once", "reject_always"])
        }
        let outcome: JSONValue = chosen.map { ["outcome": "selected", "optionId": .string($0)] } ?? ["outcome": "cancelled"]
        send(s, ["jsonrpc": "2.0", "id": id, "result": ["outcome": outcome]], log: ctx.log)
        ctx.emit(AgentStep(kind: .permission, title: d.allows ? "Allowed: \(title)" : "Denied: \(title)", isError: !d.allows))
    }

    public func run(_ ctx: RunContext) async throws -> DriverOutcome {
        let words = ExecutableResolver.split(ctx.profile.command)
        let p = try Drivers.spawn(ctx, words: words, extraArgs: [], interactive: true)
        let cmd = Drivers.commandLine(p)
        let s = State()
        s.process = p
        p.onStdout = { line in
            ctx.log.write(stream: "stdout", line: line)
            guard let m = try? JSONValue.parse(line) else {
                if !line.isEmpty { ctx.emit(AgentStep(kind: .info, title: short(line, 200), detail: line)) }
                return
            }
            if let method = m["method"]?.string {
                let params = m["params"] ?? [:]
                if let id = m["id"] {
                    // Request from the agent.
                    switch method {
                    case "session/request_permission":
                        Task { await Self.handlePermission(s, id: id, params: params, ctx) }
                    default:
                        Self.send(s, ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": .string("not supported by ToToDoDo: \(method)")]], log: ctx.log)
                    }
                } else if method == "session/update" {
                    Self.handleUpdate(s, params["update"] ?? [:], ctx)
                }
                return
            }
            if let id = m["id"]?.int {
                let c = s.lock.withLock { s.waiters.removeValue(forKey: id) }
                if let err = m["error"] {
                    c?.resume(throwing: DriverError.protocolError(err["message"]?.string ?? err.encodedString()))
                } else {
                    c?.resume(returning: m["result"] ?? .null)
                }
            }
        }
        p.onStderr = { line in ctx.log.write(stream: "stderr", line: line) }
        Log.shared.info(.agent, "spawn", ["cmd": .string(cmd), "cwd": .string(ctx.workingDirectory.path), "run": .string(ctx.runID)], trace: ctx.traceID)
        try p.start()
        ctx.onProcess(p)

        // Fail pending requests if the process dies.
        let exitTask = Task { () -> Int32 in
            let code = await p.wait()
            let waiters = s.lock.withLock { () -> [CheckedContinuation<JSONValue, Error>] in
                defer { s.waiters = [:] }
                return Array(s.waiters.values)
            }
            waiters.forEach { $0.resume(throwing: DriverError.protocolError("agent exited with code \(code)")) }
            return code
        }

        var result: HarnessResult?
        do {
            let ini = try await Self.request(s, "initialize", [
                "protocolVersion": 1,
                "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
                "clientInfo": ["name": "totododo", "version": "1"],
            ], log: ctx.log)
            let agentName = ini["agentInfo"]?["name"]?.string ?? ctx.profile.name
            ctx.emit(AgentStep(kind: .info, title: "Start · \(agentName)"))
            let env: JSONValue = .array(ctx.bridgeEnv.sorted { $0.key < $1.key }.map { ["name": .string($0.key), "value": .string($0.value)] })
            let session = try await Self.request(s, "session/new", [
                "cwd": .string(ctx.workingDirectory.path),
                "mcpServers": [["name": "totododo", "command": .string(ctx.bridgeExecutable), "args": ["mcp-stdio"], "env": env]],
            ], log: ctx.log)
            guard let sid = session["sessionId"]?.string else { throw DriverError.protocolError("no sessionId") }
            let r = try await Self.request(s, "session/prompt", ["sessionId": .string(sid), "prompt": [["type": "text", "text": .string(ctx.prompt)]]], log: ctx.log)
            Self.flushText(s, ctx)
            let stop = r["stopReason"]?.string ?? "end_turn"
            result = HarnessResult(success: stop == "end_turn", summary: "stopReason: \(stop)", costUSD: nil, turns: nil, deniedTools: [])
            ctx.emit(AgentStep(kind: .result, title: stop == "end_turn" ? "Done" : "Stopped: \(stop)", isError: stop != "end_turn"))
        } catch {
            Self.flushText(s, ctx)
            ctx.emit(AgentStep(kind: .error, title: "\(error)", isError: true))
            result = HarnessResult(success: false, summary: "\(error)", costUSD: nil, turns: nil, deniedTools: [])
        }
        p.closeStdin()
        p.terminate(grace: 3)
        let code = await exitTask.value
        return DriverOutcome(exitCode: result?.success == true ? 0 : (code == 0 ? 1 : code), result: result, commandLine: cmd)
    }
}

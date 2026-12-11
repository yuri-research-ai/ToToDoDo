import Core
import Foundation
import MCPServer
import Testing
@testable import AgentRunner

func tempDir(_ name: String = "tt") -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

@Suite struct ClaudeParserTests {
    let p = ClaudeStreamParser()

    @Test func initToolUseResult() {
        let (s1, _) = p.parse(#"{"type":"system","subtype":"init","model":"claude-x","mcp_servers":[{"name":"totododo","status":"connected"}]}"#)
        #expect(s1.first?.title == "Start · claude-x")
        #expect(s1.first?.detail.contains("totododo: connected") == true)

        let (s2, _) = p.parse(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Closing ABC-1"},{"type":"tool_use","id":"tu1","name":"mcp__youtrack__update_issue","input":{"issue_id":"ABC-1","state":"Fixed"}}]}}"#)
        #expect(s2.map(\.kind) == [.text, .toolCall])
        #expect(s2[1].title == "youtrack · update_issue: ABC-1")
        #expect(s2[1].toolUseID == "tu1")

        let (s3, _) = p.parse(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","is_error":true,"content":[{"type":"text","text":"403 Forbidden"}]}]}}"#)
        #expect(s3.first?.isError == true)
        #expect(s3.first?.title.contains("403") == true)

        let (s4, r) = p.parse(#"{"type":"result","subtype":"success","is_error":false,"result":"Done: 1 closed","total_cost_usd":0.12,"num_turns":4,"permission_denials":[{"tool_name":"Bash"}]}"#)
        #expect(r?.success == true)
        #expect(r?.deniedTools == ["Bash"])
        #expect(s4.first?.kind == .result)

        let (s5, r5) = p.parse(#"{"type":"result","subtype":"error_max_turns","is_error":true}"#)
        #expect(r5?.success == false)
        #expect(s5.first?.isError == true)

        let (s6, _) = p.parse("not json")
        #expect(s6.first?.kind == .info)
    }
}

@Suite struct ProfileRuleTests {
    @Test func matching() {
        let rules = ["mcp__totododo", "mcp__youtrack__get_issue", "Bash(git status)", "Bash(ls:*)", "totododo_*", "Read"]
        #expect(HarnessProfile.matches(rules: rules, tool: "mcp__totododo__upsert_task", argument: nil))
        #expect(!HarnessProfile.matches(rules: rules, tool: "mcp__totododox__a", argument: nil))
        #expect(HarnessProfile.matches(rules: rules, tool: "mcp__youtrack__get_issue", argument: nil))
        #expect(!HarnessProfile.matches(rules: rules, tool: "mcp__youtrack__update_issue", argument: nil))
        #expect(HarnessProfile.matches(rules: rules, tool: "Bash", argument: "git status"))
        #expect(!HarnessProfile.matches(rules: rules, tool: "Bash", argument: "git push"))
        #expect(HarnessProfile.matches(rules: rules, tool: "Bash", argument: "ls -la"))
        #expect(HarnessProfile.matches(rules: rules, tool: "totododo_list_tasks", argument: nil))
        #expect(HarnessProfile.matches(rules: rules, tool: "Read", argument: "/etc/hosts"))
        #expect(!HarnessProfile.matches(rules: rules, tool: "Write", argument: nil))
        #expect(HarnessProfile.rule(tool: "Bash", argument: "rm -rf x") == "Bash(rm -rf x)")
        #expect(HarnessProfile.rule(tool: "mcp__youtrack__update_issue", argument: nil) == "mcp__youtrack__update_issue")
    }

    @Test func split() {
        #expect(ExecutableResolver.split(#"opencode acp --x "two words" 'q'"#) == ["opencode", "acp", "--x", "two words", "q"])
        #expect(ExecutableResolver.split("claude") == ["claude"])
        #expect(ExecutableResolver.split(#"a "" b"#) == ["a", "", "b"])
    }

    @Test func profilesPersistAndGrow() {
        let url = tempDir().appendingPathComponent("profiles.json")
        let s = ProfileStore(url: url)
        #expect(s.all().map(\.id) == ["claude", "opencode"])
        s.allowAlways(profile: "claude", rule: "mcp__youtrack__update_issue")
        let s2 = ProfileStore(url: url)
        #expect(s2.get("claude")?.allowedTools.contains("mcp__youtrack__update_issue") == true)
        s2.revoke(profile: "claude", rule: "mcp__youtrack__update_issue")
        #expect(ProfileStore(url: url).get("claude")?.allowedTools == ["mcp__totododo"])
    }

    @Test func claudeArguments() {
        let ctx = RunContext(runID: "r1", traceID: "t1", profile: .claudeDefault, prompt: "PROMPT", workingDirectory: tempDir(),
                             bridgeExecutable: "/x/ToToDoDo", mcpConfigURL: URL(fileURLWithPath: "/tmp/m.json"), environment: [:],
                             log: Log(config: .init(directory: tempDir(), mirrorToOSLog: false)).agentRunWriter(runID: "r1"),
                             broker: PermissionBroker(profiles: ProfileStore(url: tempDir().appendingPathComponent("p.json"))),
                             emit: { _ in }, onProcess: { _ in })
        let a = ClaudeCodeDriver.arguments(ctx)
        #expect(Array(a.prefix(2)) == ["-p", "PROMPT"])
        #expect(a.contains("--permission-prompt-tool"))
        #expect(Array(a.suffix(3)) == ["--allowedTools", "mcp__totododo", "mcp__totododo__permission_prompt"])
        #expect(a.contains("--permission-mode") && a.contains("default"))
        #expect(a.contains(#"{"disableAllHooks":true}"#))
        #expect(!a.contains("--setting-sources"), "user settings must load: they carry the user's MCP servers")
        let cfg = ClaudeCodeDriver.mcpConfig(ctx)
        #expect(cfg["mcpServers"]?["totododo"]?["env"]?["TOTODODO_RUN"]?.string == "r1")
        #expect(cfg["mcpServers"]?["totododo"]?["args"] == ["mcp-stdio"])
    }
}

@Suite struct BrokerTests {
    func broker(timeout: Int = 60, rules: [String] = ["mcp__totododo"]) -> (PermissionBroker, ProfileStore) {
        let ps = ProfileStore(url: tempDir().appendingPathComponent("p.json"))
        var p = HarnessProfile.claudeDefault
        p.allowedTools = rules
        p.permissionTimeoutSeconds = timeout
        ps.save(p)
        return (PermissionBroker(profiles: ps), ps)
    }

    @Test func unknownRunIsDenied() async {
        let (b, _) = broker()
        #expect(await b.request(runID: "nope", tool: "Bash", input: [:], trace: nil) == .deny)
    }

    @Test func ruleAllowsWithoutAsking() async {
        let (b, _) = broker()
        b.registerRun("r", profile: "claude")
        #expect(await b.request(runID: "r", tool: "mcp__totododo__list_tasks", input: [:], trace: nil) == .allowOnce)
        #expect(b.current.isEmpty)
    }

    @Test func userAnswersAndAlwaysAllowPersists() async throws {
        let (b, ps) = broker()
        b.registerRun("r", profile: "claude")
        let t = Task { await b.request(runID: "r", tool: "Bash", input: ["command": "git commit -m wip"], trace: nil) }
        var req: PermissionRequest?
        for _ in 0..<100 {
            req = b.current.first
            if req != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let r = try #require(req)
        #expect(r.suggestedRule == "Bash(git commit:*)")
        b.answer(r.id, .allowAlways)
        #expect(await t.value == .allowAlways)
        #expect(ps.get("claude")?.allowedTools.contains("Bash(git commit:*)") == true)
        // Next identical call passes by rule.
        #expect(await b.request(runID: "r", tool: "Bash", input: ["command": "git commit -m other"], trace: nil) == .allowOnce)
    }

    @Test func timeoutDenies() async {
        let (b, _) = broker(timeout: 1)
        b.registerRun("r", profile: "claude")
        let d = await b.request(runID: "r", tool: "Write", input: ["file_path": "/tmp/x"], trace: nil)
        #expect(d == .timeout)
        #expect(!d.allows)
    }

    @Test func endingRunDeniesPending() async throws {
        let (b, _) = broker()
        b.registerRun("r", profile: "claude")
        let t = Task { await b.request(runID: "r", tool: "Write", input: [:], trace: nil) }
        for _ in 0..<100 where b.current.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        b.endRun("r")
        #expect(await t.value == .deny)
    }

    @Test func claudeToolOutputShape() async throws {
        let (b, _) = broker()
        b.registerRun("r", profile: "claude")
        let tool = b.claudePermissionTool()
        let ok = try await tool.handler(["tool_name": "mcp__totododo__get_task", "input": ["id": "1"]],
                                        RequestContext(sessionID: nil, agent: "a", traceID: "t", runID: "r"))
        #expect(ok["behavior"]?.string == "allow")
        #expect(ok["updatedInput"]?["id"]?.string == "1")
        let no = try await tool.handler(["tool_name": "Bash", "input": ["command": "x"]],
                                        RequestContext(sessionID: nil, agent: "a", traceID: "t", runID: "unknown"))
        #expect(no["behavior"]?.string == "deny")
    }
}

@MainActor
@Suite struct RunnerTests {
    func runner(_ profile: HarnessProfile) throws -> AgentRunner {
        let dir = tempDir()
        setenv("TOTODODO_DATA_DIR", dir.path, 1)
        let ps = ProfileStore(url: dir.appendingPathComponent("profiles.json"))
        ps.save(profile)
        let r = AgentRunner(store: try TaskStore.inMemory(), profiles: ps, bridgeExecutable: "/usr/bin/true")
        r.defaultProfileID = profile.id
        return r
    }

    func waitIdle(_ r: AgentRunner, seconds: Double = 20) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        try await Task.sleep(nanoseconds: 50_000_000)
        while (r.isBusy || !r.queue.isEmpty), Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
    }

    @Test func customCommandSucceeds() async throws {
        let p = HarnessProfile(id: "echo", name: "echo", kind: .custom, command: "/bin/echo", allowedTools: [])
        let r = try runner(p)
        r.enqueue(RunRequest(profileID: "echo", trigger: "manual", title: "t", prompt: "hello"))
        try await waitIdle(r)
        let rec = try #require(r.history.first)
        #expect(rec.status == .succeeded)
        #expect(rec.exitCode == 0)
        #expect(rec.logTail.contains("hello"))
    }

    @Test func failureAndMissingExecutable() async throws {
        let p = HarnessProfile(id: "f", name: "f", kind: .custom, command: "/usr/bin/false", allowedTools: [])
        let r = try runner(p)
        r.enqueue(RunRequest(profileID: "f", trigger: "manual", title: "t", prompt: "x"))
        try await waitIdle(r)
        #expect(r.history.first?.status == .failed)

        let missing = HarnessProfile(id: "m", name: "m", kind: .custom, command: "definitely-not-a-binary-xyz", allowedTools: [])
        let r2 = try runner(missing)
        r2.enqueue(RunRequest(profileID: "m", trigger: "manual", title: "t", prompt: "x"))
        try await waitIdle(r2)
        #expect(r2.history.first?.status == .failed)
        #expect(r2.history.first?.error?.contains("not found") == true)
    }

    @Test func timeoutKills() async throws {
        let script = tempDir().appendingPathComponent("slow.sh")
        try "#!/bin/sh\necho start\nsleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        var p = HarnessProfile(id: "slow", name: "slow", kind: .custom, command: script.path, allowedTools: [])
        p.timeoutMinutes = 1
        let r = try runner(p)
        r.enqueue(RunRequest(profileID: "slow", trigger: "manual", title: "t", prompt: "x"))
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(r.isBusy)
        r.stop()
        try await waitIdle(r, seconds: 10)
        #expect(r.history.first?.status == .cancelled)
    }

    @Test func oneAtATimeQueue() async throws {
        let p = HarnessProfile(id: "echo", name: "echo", kind: .custom, command: "/bin/echo", allowedTools: [])
        let r = try runner(p)
        for i in 0..<3 { r.enqueue(RunRequest(profileID: "echo", trigger: "manual", title: "t\(i)", prompt: "run \(i)")) }
        #expect(r.queue.count == 2)
        try await waitIdle(r)
        #expect(r.history.filter { $0.status == .succeeded }.count == 3)
    }

    @Test func freePromptRuns() async throws {
        let p = HarnessProfile(id: "echo", name: "echo", kind: .custom, command: "/bin/echo", allowedTools: [])
        let r = try runner(p)
        #expect(r.runPrompt("   ") == nil)
        let id = try #require(r.runPrompt("Summarise my P0 tasks\nand more"))
        try await waitIdle(r)
        let rec = try #require(r.history.first { $0.id == id })
        #expect(rec.trigger == "prompt" && rec.status == .succeeded)
        #expect(rec.prompt.contains("# Summarise my P0 tasks"))
    }

    @Test func unackedOutboxIsMarkedFailed() async throws {
        // A fake agent that claims outbox items through the store and exits without ack.
        let p = HarnessProfile(id: "echo", name: "echo", kind: .custom, command: "/bin/echo", allowedTools: [])
        let r = try runner(p)
        r.store.outboxDelay = 0
        let t = try r.store.create(TaskItem(title: "x"), links: [LinkDraft(source: .youtrack, externalID: "A-1")])
        try r.store.update(id: t.id, TaskPatch(status: .done))
        _ = try r.store.claimOutbox(by: "echo")
        r.enqueue(RunRequest(profileID: "echo", trigger: "outbox", title: "o", prompt: "x"))
        try await waitIdle(r)
        let o = try #require(try r.store.outbox().first)
        #expect(o.state == .failed)
    }

    @Test func assignmentPromptCarriesTask() {
        let t = TaskItem(title: "Ответить Пете", notes: "см. тред", links: [TaskLink(taskID: "x", source: .slack, externalID: "C1/1", url: "https://s/1")])
        let s = AgentRunner.assignmentPrompt(t)
        #expect(s.contains("Ответить Пете"))
        #expect(s.contains("см. тред"))
        #expect(s.contains("slack C1/1"))
        #expect(s.contains("complete_task"))
    }
}

@Suite struct EnvironmentTests {
    @Test func cleanEnvironmentDropsSessionMarkers() {
        let e = Drivers.cleanEnvironment(from: ["HOME": "/h", "CLAUDECODE": "1", "CLAUDE_CODE_SESSION_ID": "x", "SECRET_TOKEN": "s", "LANG": "ru_RU.UTF-8"])
        #expect(e["HOME"] == "/h")
        #expect(e["LANG"] == "ru_RU.UTF-8")
        #expect(e["CLAUDECODE"] == nil)
        #expect(e["CLAUDE_CODE_SESSION_ID"] == nil)
        #expect(e["SECRET_TOKEN"] == nil)
        #expect(e["PATH"]?.contains(".local/bin") == true)
    }
}

@MainActor
@Suite struct SchedulerTests {
    @Test func intervalsAndDedup() throws {
        let dir = tempDir()
        setenv("TOTODODO_DATA_DIR", dir.path, 1)
        let ps = ProfileStore(url: dir.appendingPathComponent("p.json"))
        // A profile whose runs block, so queued items stay visible.
        let script = dir.appendingPathComponent("wait.sh")
        try "#!/bin/sh\nsleep 5\n".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        ps.save(HarnessProfile(id: "w", name: "w", kind: .custom, command: script.path, allowedTools: []))
        let runner = AgentRunner(store: try TaskStore.inMemory(), profiles: ps, bridgeExecutable: "/usr/bin/true")
        runner.defaultProfileID = "w"
        let defaults = UserDefaults(suiteName: "tt-sched-\(UUID().uuidString)")!
        let sched = SyncScheduler(runner: runner, defaults: defaults)
        var t = Date(timeIntervalSince1970: 1_800_000_000)
        sched.now = { t }
        let servers = ["youtrack", "nebius"]
        #expect(sched.tick(servers: servers).isEmpty, "all off by default")
        sched.setInterval("youtrack", minutes: 60)
        #expect(sched.tick(servers: servers) == ["youtrack"])
        #expect(sched.tick(servers: servers).isEmpty, "not again within the interval")
        t = t.addingTimeInterval(61 * 60)
        #expect(sched.tick(servers: servers) == ["youtrack"])
        // The second sync is queued behind the first one, not duplicated.
        #expect(runner.queue.filter { $0.title == "Sync youtrack" }.count <= 1)
        runner.stop()
    }
}

@Suite struct SourceContextTests {
    @Test func youtrackBase() {
        let d = UserDefaults(suiteName: "tt-ctx-\(UUID().uuidString)")!
        #expect(AgentRunner.sourceContext(for: "sync-youtrack", defaults: d).isEmpty)
        d.set("https://x.youtrack.cloud/", forKey: "youtrackBaseURL")
        #expect(AgentRunner.sourceContext(for: "sync-youtrack", defaults: d).contains("https://x.youtrack.cloud/issue/<id>"))
        #expect(AgentRunner.sourceContext(for: "sync-slack", defaults: d).isEmpty)
    }
}

@MainActor
@Suite struct MaterialRunTests {
    @Test func runWithoutMinutesMarksFailed() async throws {
        let dir = tempDir()
        setenv("TOTODODO_DATA_DIR", dir.path, 1)
        let ps = ProfileStore(url: dir.appendingPathComponent("p.json"))
        ps.save(HarnessProfile(id: "echo", name: "echo", kind: .custom, command: "/bin/echo", allowedTools: []))
        let r = AgentRunner(store: try TaskStore.inMemory(), profiles: ps, bridgeExecutable: "/usr/bin/true")
        r.defaultProfileID = "echo"
        let m = try r.store.createMaterial(body: "transcript")
        r.processMaterial(m)
        #expect(r.history.isEmpty || r.isBusy)
        r.processMaterial(m) // no duplicate run
        let deadline = Date().addingTimeInterval(10)
        try await Task.sleep(nanoseconds: 100_000_000)
        while (r.isBusy || !r.queue.isEmpty), Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(r.history.count == 1)
        let after = try #require(try r.store.material(id: m.id))
        #expect(after.status == .failed)
        #expect(after.error == "the agent did not save minutes")
        #expect(after.runID == r.history.first?.id)
        #expect(r.history.first?.prompt.contains(m.id) == true)
    }
}


@Suite struct CatalogTests {
    @Test func parseMcpList() {
        let out = """
        Checking MCP server health…

        claude.ai slack: https://example.invalid/mcp?key=SECRET - ✔ Connected
        plugin:slack-by-salesforce:slack: npx -y something --token abc - ! Needs authentication
        youtrack: docker run -e TOKEN=x yt - ✔ Connected
        nebius: uvx nebius-mcp - Not checked (folder not trusted; run `claude` here)
        broken: /bin/nope - ✗ Failed to connect
        totododo: /Applications/ToToDoDo.app/Contents/MacOS/ToToDoDo mcp-stdio - ✔ Connected
        """
        let list = McpCatalog.parse(out)
        #expect(list.map(\.name) == ["claude.ai slack", "plugin:slack-by-salesforce:slack", "youtrack", "nebius", "broken"])
        #expect(list.map(\.status) == [.connected, .needsAuth, .connected, .notChecked, .failed])
        #expect(list.filter(\.status.usable).map(\.name) == ["claude.ai slack", "youtrack", "nebius"])
        #expect(!String(describing: list).contains("SECRET"))
        #expect(list[0].toolPrefix == "mcp__claude_ai_slack__")
        #expect(list[1].toolPrefix == "mcp__plugin_slack-by-salesforce_slack__")
    }

    @Test func recipesAndOwnership() {
        #expect(ServerRecipe.of("youtrack") == .youtrack)
        #expect(ServerRecipe.of("claude.ai slack") == .slack)
        #expect(ServerRecipe.of("Google Drive") == .google)
        #expect(ServerRecipe.of("nebius") == .generic)
        let n = TaskLink(taskID: "t", source: .other, externalID: "mcp:nebius:42")
        #expect(ServerRecipe.owns(server: "nebius", link: n))
        #expect(!ServerRecipe.owns(server: "claude.ai Meetings", link: n))
        #expect(ServerRecipe.owns(server: "youtrack", link: TaskLink(taskID: "t", source: .youtrack, externalID: "IS-1")))
        let p = ServerRecipe.prompt(for: McpServerEntry(name: "nebius", status: .connected))
        #expect(p.contains("mcp:nebius:"))
        #expect(p.contains("mcp__nebius__"))
        #expect(ServerRecipe.prompt(for: McpServerEntry(name: "youtrack", status: .connected)).contains("mcp__youtrack__"))
    }
}

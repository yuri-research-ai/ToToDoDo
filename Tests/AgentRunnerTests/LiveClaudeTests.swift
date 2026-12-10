import Core
import Foundation
import MCPServer
import Testing
@testable import AgentRunner

/// Runs the real `claude` CLI against an in-process ToToDoDo MCP server.
/// Opt-in (costs tokens): `TOTODODO_LIVE=1 scripts/test.sh --filter LiveClaude`.
/// Needs `swift build` first (the stdio bridge is the built ToToDoDo binary).
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TOTODODO_LIVE"] == "1"), .serialized)
struct LiveClaudeTests {
    final class Seen: @unchecked Sendable {
        var requests: [PermissionRequest] = []
    }

    func setUp(answer: PermissionDecision) throws -> (AgentRunner, TaskStore, MCPServer, Seen) {
        let dir = tempDir("tt-live")
        setenv("TOTODODO_DATA_DIR", dir.path, 1)
        let store = try TaskStore.inMemory()
        let token = try MCPToken.loadOrCreate(at: AppPaths.tokenURL)
        let server = MCPServer(store: store, token: token)
        let port = try server.start(port: 0)
        try ServerInfo.write(ServerInfo(port: port, pid: getpid()), to: AppPaths.serverInfoURL)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bridge = root.appendingPathComponent(".build/out/Products/Debug/ToToDoDo").path
        let ps = ProfileStore(url: dir.appendingPathComponent("profiles.json"))
        var p = HarnessProfile.claudeDefault
        p.timeoutMinutes = 4
        p.permissionTimeoutSeconds = 60
        ps.save(p)
        let runner = AgentRunner(store: store, profiles: ps, bridgeExecutable: bridge)
        runner.defaultProfileID = p.id
        server.register(runner.broker.claudePermissionTool())
        let seen = Seen()
        runner.onPermissionRequest = { req in
            seen.requests.append(req)
            runner.broker.answer(req.id, answer)
        }
        return (runner, store, server, seen)
    }

    func waitIdle(_ r: AgentRunner) async throws {
        try await Task.sleep(nanoseconds: 200_000_000)
        let deadline = Date().addingTimeInterval(720)
        while (r.isBusy || !r.queue.isEmpty), Date() < deadline { try await Task.sleep(nanoseconds: 200_000_000) }
    }

    @Test func allowedBashThenUpsert() async throws {
        let (runner, store, server, seen) = try setUp(answer: .allowOnce)
        defer { server.stop() }
        runner.enqueue(RunRequest(profileID: "claude", trigger: "manual", title: "live allow", prompt: """
        Run the shell command `mkdir -p tt-allow && echo tt-allow-ok` with the Bash tool. Then call the totododo upsert_task tool with title set \
        to exactly the command's output. Do nothing else.
        """))
        try await waitIdle(runner)
        let rec = try #require(runner.history.first)
        print("LIVE allow:", rec.status, rec.error ?? "", "\n", rec.logTail)
        #expect(seen.requests.contains { $0.tool == "Bash" })
        #expect(try store.tasks().contains { $0.title == "tt-allow-ok" })
        #expect(rec.status == .succeeded)
    }

    @Test func deniedBashStops() async throws {
        let (runner, store, server, seen) = try setUp(answer: .deny)
        defer { server.stop() }
        runner.enqueue(RunRequest(profileID: "claude", trigger: "manual", title: "live deny", prompt: """
        Run the shell command `mkdir -p tt-deny && echo tt-deny-ok` with the Bash tool. If and only if it succeeded, call the totododo upsert_task \
        tool with title set to exactly the command's output. Do nothing else.
        """))
        try await waitIdle(runner)
        let rec = try #require(runner.history.first)
        print("LIVE deny:", rec.status, rec.error ?? "", "\n", rec.logTail)
        #expect(seen.requests.contains { $0.tool == "Bash" })
        #expect(try !store.tasks().contains { $0.title == "tt-deny-ok" })
    }
}

extension LiveClaudeTests {
    /// UI close → outbox → automatic process-outbox run → claim → (source action denied) → ack.
    @Test func outboxChainWithoutTouchingSources() async throws {
        let (runner, store, server, seen) = try setUp(answer: .deny)
        defer { server.stop() }
        store.outboxDelay = 1
        let t = try store.create(TaskItem(title: "Проверка цепочки outbox"),
                                 links: [LinkDraft(source: .youtrack, externalID: "TTDODO-999999", url: "https://example.invalid/issue/TTDODO-999999")])
        try store.update(id: t.id, TaskPatch(status: .done)) // the user's click
        runner.outboxChanged()
        try await Task.sleep(nanoseconds: 2_500_000_000)
        #expect(runner.isBusy || !runner.history.isEmpty, "run starts by itself after the undo window")
        try await waitIdle(runner)
        let rec = try #require(runner.history.first)
        print("LIVE outbox:", rec.status, rec.error ?? "", "\n", rec.logTail, "\nasked:", seen.requests.map(\.tool))
        #expect(rec.trigger == "outbox")
        let o = try #require(try store.outbox().first)
        #expect(o.state == .failed || o.state == .done)
        #expect(o.error != "the agent did not acknowledge it", "the agent acknowledged the item itself")
    }
}

/// `TOTODODO_LIVE=1 scripts/test.sh --filter LiveACP` — real `opencode acp`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TOTODODO_LIVE"] == "1"), .serialized)
struct LiveACPTests {
    @Test func opencodeCreatesTaskOverACP() async throws {
        let base = LiveClaudeTests()
        let (runner, store, server, seen) = try base.setUp(answer: .allowOnce)
        defer { server.stop() }
        var p = HarnessProfile.opencodeDefault
        p.timeoutMinutes = 4
        runner.profiles.save(p)
        runner.defaultProfileID = p.id
        runner.enqueue(RunRequest(profileID: p.id, trigger: "manual", title: "live acp", prompt: """
        Call the totododo MCP tool upsert_task with title exactly "acp-ok". Do nothing else.
        """))
        try await base.waitIdle(runner)
        let rec = try #require(runner.history.first)
        print("LIVE acp:", rec.status, rec.error ?? "", "\n", rec.logTail, "\nasked:", seen.requests.map(\.tool))
        #expect(try store.tasks().contains { $0.title == "acp-ok" })
        #expect(rec.status == .succeeded)
    }
}

/// Real sync recipes against the user's sources, read-only, into a temp store.
/// `TOTODODO_LIVE_SYNC=youtrack|slack scripts/test.sh --filter LiveSync`
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TOTODODO_LIVE_SYNC"] != nil), .serialized)
struct LiveSyncTests {
    static func readOnly(_ tool: String) -> Bool {
        let t = tool.lowercased()
        if t.contains("raw_query") || t.contains("execute") || t.contains("update") || t.contains("create") || t.contains("delete")
            || t.contains("add_") || t.contains("send") || t.contains("post") || t.contains("react") { return false }
        return ["get_", "search", "list_", "read_", "find", "current_user", "resolve_user", "toolsearch"].contains { t.contains($0) }
    }

    @Test func syncTwiceNoDuplicates() async throws {
        let which = ProcessInfo.processInfo.environment["TOTODODO_LIVE_SYNC"] ?? "youtrack"
        let source: LinkSource = which == "slack" ? .slack : .youtrack
        let base = LiveClaudeTests()
        let (runner, store, server, _) = try base.setUp(answer: .deny)
        defer { server.stop() }
        var p = runner.profiles.get("claude")!
        p.timeoutMinutes = 12
        runner.profiles.save(p)
        final class Log2: @unchecked Sendable { var allowed: [String] = []; var denied: [String] = [] }
        let log = Log2()
        runner.onPermissionRequest = { req in
            if Self.readOnly(req.tool) { log.allowed.append(req.tool); runner.broker.answer(req.id, .allowOnce) }
            else { log.denied.append(req.tool); runner.broker.answer(req.id, .deny) }
        }
        var counts: [Int] = []
        for round in 1...2 {
            runner.sync(source)
            try await base.waitIdle(runner)
            let rec = try #require(runner.history.first)
            let n = try store.tasks(TaskFilter(statuses: nil, source: source)).count
            counts.append(n)
            print("LIVE sync \(which) round \(round):", rec.status, rec.error ?? "", "tasks:", n, String(format: "%.0fs", rec.duration ?? 0))
            print(rec.logTail.split(separator: "\n").suffix(4).joined(separator: "\n"))
        }
        print("allowed:", Set(log.allowed).sorted(), "denied:", Set(log.denied).sorted())
        let ids = try store.tasks(TaskFilter(statuses: nil, source: source)).flatMap { $0.links.filter { $0.source == source }.map(\.externalID) }
        #expect(Set(ids).count == ids.count, "one task per external id")
        #expect(counts[0] == counts[1] || counts[1] - counts[0] <= 1, "second run adds no duplicates")
        print("SAMPLE:", try store.tasks(TaskFilter(statuses: nil, source: source, limit: 5)).map { "\($0.title) [\($0.links.first?.externalID ?? "")]" })
    }
}

extension LiveClaudeTests {
    @Test func materialToMinutes() async throws {
        let (runner, store, server, seen) = try setUp(answer: .deny)
        defer { server.stop() }
        let transcript = """
        Юра: Привет. По релизу 2.4 — что с миграциями?
        Аня: Миграции готовы, но нужен прогон на стейдже. Я сделаю до четверга.
        Юра: Ок. Я тогда проверю права доступа к новому бакету до пятницы.
        Петя: А кто пишет release notes?
        Юра: Давай ты, Петя.
        Петя: Ладно. Решили: релиз в понедельник, если стейдж зелёный.
        Аня: Ещё вопрос по мониторингу — не решили, кто дежурит в выходные.
        """
        let m = try store.createMaterial(title: nil, body: transcript, hint: "Я — Юра.")
        runner.processMaterial(m)
        try await waitIdle(runner)
        let rec = try #require(runner.history.first)
        let after = try #require(try store.material(id: m.id))
        print("LIVE material:", rec.status, after.status, after.title, "\n", after.minutes, "\nITEMS:", after.items.map { "\($0.text) | \($0.owner ?? "-") | mine=\($0.mine)" }, "\nasked:", seen.requests.map(\.tool))
        #expect(after.status == .done)
        #expect(after.items.count >= 3)
        #expect(after.items.contains { $0.mine })
        #expect(try store.tasks().isEmpty, "the agent does not create tasks")
        #expect(rec.logTail.contains("[text]"))
    }
}

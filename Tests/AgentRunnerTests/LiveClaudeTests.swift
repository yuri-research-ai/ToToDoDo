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
        let deadline = Date().addingTimeInterval(300)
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
        #expect(o.error != "агент не подтвердил выполнение", "the agent acknowledged the item itself")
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

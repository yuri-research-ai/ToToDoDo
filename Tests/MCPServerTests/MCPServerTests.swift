import Core
import Foundation
import Testing
@testable import MCPServer

let testToken = String(repeating: "ab", count: 32)

func ctx(_ agent: String = "claude-code") -> RequestContext {
    RequestContext(sessionID: nil, agent: agent, traceID: Trace.new(), runID: nil)
}

func rpc(_ server: MCPServer, _ method: String, _ params: JSONValue = [:], id: Int = 1, agent: String = "claude-code") async throws -> JSONValue {
    let msg: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]
    let (out, _) = await server.handleJSONRPC(msg.encoded(), ctx: ctx(agent))
    return try JSONValue.parse(try #require(out))
}

func call(_ server: MCPServer, _ tool: String, _ args: JSONValue, agent: String = "claude-code") async throws -> (JSONValue, Bool) {
    let r = try await rpc(server, "tools/call", ["name": .string(tool), "arguments": args], agent: agent)
    let result = try #require(r["result"])
    return (result["structuredContent"] ?? .null, result["isError"]?.bool ?? false)
}

@Suite struct MCPProtocolTests {
    @Test func initializeAndList() async throws {
        let s = MCPServer(store: try TaskStore.inMemory(), token: testToken)
        let msg: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                              "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "claude-code", "version": "2"]]]
        let (out, session) = await s.handleJSONRPC(msg.encoded(), ctx: ctx())
        let r = try JSONValue.parse(try #require(out))
        #expect(r["result"]?["protocolVersion"]?.string == "2025-06-18")
        #expect(r["result"]?["serverInfo"]?["name"]?.string == "totododo")
        #expect(session != nil)
        #expect(s.agentName(header: nil, session: session) == "claude-code")

        let tools = try await rpc(s, "tools/list")
        let names = tools["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? []
        #expect(Set(names) == ["upsert_task", "upsert_tasks", "list_tasks", "get_task", "update_task", "complete_task", "add_link", "remove_link",
                               "sync_report", "list_outbox", "claim_outbox", "ack_outbox",
                               "get_material", "list_materials", "save_minutes"])
        #expect(!names.contains { $0.contains("delete") })

        let prompts = try await rpc(s, "prompts/list")
        #expect(prompts["result"]?["prompts"]?.array?.count == 7)
        let p = try await rpc(s, "prompts/get", ["name": "process-outbox"])
        #expect(p["result"]?["messages"]?.array?.first?["content"]?["text"]?.string?.contains("claim_outbox") == true)

        let unknown = try await rpc(s, "nope")
        #expect(unknown["error"]?["code"]?.int == -32601)
        // Notifications get no response.
        let (none, _) = await s.handleJSONRPC((["jsonrpc": "2.0", "method": "notifications/initialized"] as JSONValue).encoded(), ctx: ctx())
        #expect(none == nil)
        let (bad, _) = await s.handleJSONRPC(Data("{nope".utf8), ctx: ctx())
        #expect(try JSONValue.parse(try #require(bad))["error"]?["code"]?.int == -32700)
    }

    @Test func unknownVersionFallsBackToLatest() async throws {
        let s = MCPServer(store: try TaskStore.inMemory(), token: testToken)
        let r = try await rpc(s, "initialize", ["protocolVersion": "1999-01-01", "clientInfo": ["name": "x"]])
        #expect(r["result"]?["protocolVersion"]?.string == MCPServer.supportedVersions[0])
    }
}

@Suite struct MCPToolTests {
    @Test func upsertKeepsSourceCompletionTime() async throws {
        let store = try TaskStore.inMemory()
        let s = MCPServer(store: store, token: testToken)
        // Created already done: completed_at is taken from the source, not "now".
        let (r1, e1) = try await call(s, "upsert_task", ["source": "youtrack", "external_id": "IS-1", "title": "old",
                                                         "status": "done", "completed_at": "2026-03-05T10:00:00Z"])
        #expect(!e1)
        #expect(r1["task"]?["completed_at"]?.string == "2026-03-05T10:00:00Z")
        // Closing an existing open task with a source time.
        _ = try await call(s, "upsert_task", ["source": "youtrack", "external_id": "IS-2", "title": "open"])
        let (r2, _) = try await call(s, "upsert_task", ["source": "youtrack", "external_id": "IS-2", "status": "done",
                                                        "completed_at": "2026-04-01"])
        #expect(r2["task"]?["status"]?.string == "done")
        #expect(r2["task"]?["completed_at"]?.string != nil)
        let t2 = try #require(try store.task(source: .youtrack, externalID: "IS-2"))
        #expect(Calendar.current.dateComponents([.year, .month, .day], from: t2.completedAt!) == DateComponents(year: 2026, month: 4, day: 1))
        // Ignored for open tasks; rejected when malformed or in the future.
        _ = try await call(s, "upsert_task", ["source": "youtrack", "external_id": "IS-3", "title": "open", "completed_at": "2026-01-01"])
        #expect(try store.task(source: .youtrack, externalID: "IS-3")?.completedAt == nil)
        let (_, e4) = try await call(s, "upsert_task", ["title": "x", "status": "done", "completed_at": "yesterday"])
        #expect(e4)
        let (_, e5) = try await call(s, "upsert_task", ["title": "x", "status": "done", "completed_at": "2999-01-01"])
        #expect(e5)
        #expect(try store.outbox().isEmpty)
    }

    @Test func upsertListCompleteFlow() async throws {
        let store = try TaskStore.inMemory()
        let s = MCPServer(store: store, token: testToken)
        let args: JSONValue = ["source": "youtrack", "external_id": "ABC-1", "url": "https://yt/issue/ABC-1", "title": "Fix login",
                               "priority": 1, "due": "2026-12-20", "tags": ["auth"]]
        let (r1, e1) = try await call(s, "upsert_task", args)
        #expect(!e1)
        #expect(r1["created"]?.bool == true)
        #expect(r1["task"]?["status"]?.string == "inbox")
        #expect(r1["task"]?["created_by"]?.string == "claude-code")
        #expect(r1["task"]?["due"]?.string == "2026-12-20")
        let (r2, _) = try await call(s, "upsert_task", args)
        #expect(r2["created"]?.bool == false)
        #expect(try store.tasks().count == 1)

        let (list, _) = try await call(s, "list_tasks", ["source": "youtrack"])
        #expect(list["count"]?.int == 1)
        let (got, _) = try await call(s, "get_task", ["source": "youtrack", "external_id": "ABC-1"])
        #expect(got["task"]?["title"]?.string == "Fix login")

        let (done, _) = try await call(s, "complete_task", ["source": "youtrack", "external_id": "ABC-1"])
        #expect(done["task"]?["status"]?.string == "done")
        #expect(try store.outbox().isEmpty, "agent completion does not create outbox work")
        let (open, _) = try await call(s, "list_tasks", [:])
        #expect(open["count"]?.int == 0)
        let (all, _) = try await call(s, "list_tasks", ["status": "all"])
        #expect(all["count"]?.int == 1)
    }

    @Test func lockedPriorityIsReported() async throws {
        let store = try TaskStore.inMemory()
        let s = MCPServer(store: store, token: testToken)
        let t = try store.create(TaskItem(title: "mine", priority: 0))
        #expect(t.priorityLocked)
        let (r, _) = try await call(s, "update_task", ["id": .string(t.id), "priority": 3, "notes": "context"])
        #expect(r["ignored_fields"]?.array == ["priority"])
        #expect(r["task"]?["priority"]?.int == 0)
        #expect(r["task"]?["notes"]?.string == "context")
    }

    @Test func outboxRoundTrip() async throws {
        let store = try TaskStore.inMemory()
        store.outboxDelay = 0
        let s = MCPServer(store: store, token: testToken)
        let t = try store.create(TaskItem(title: "close me"), links: [LinkDraft(source: .youtrack, externalID: "A-1")])
        try store.update(id: t.id, TaskPatch(status: .done))
        let (list, _) = try await call(s, "list_outbox", [:])
        #expect(list["items"]?.array?.count == 1)
        #expect(list["items"]?.array?.first?["external_id"]?.string == "A-1")
        let (claimed, _) = try await call(s, "claim_outbox", [:])
        let id = try #require(claimed["items"]?.array?.first?["id"]?.string)
        let (ack, _) = try await call(s, "ack_outbox", ["id": .string(id), "success": true])
        #expect(ack["item"]?["state"]?.string == "done")
        #expect(try store.task(id: t.id)?.links.first?.closedInSourceAt != nil)
    }

    @Test func errorsAreToolErrors() async throws {
        let s = MCPServer(store: try TaskStore.inMemory(), token: testToken)
        let (_, e1) = try await call(s, "upsert_task", ["source": "youtrack"])
        #expect(e1)
        let (_, e2) = try await call(s, "get_task", ["id": "missing"])
        #expect(e2)
        let (_, e3) = try await call(s, "upsert_task", ["title": "x", "priority": 9])
        #expect(e3)
        let (_, e4) = try await call(s, "upsert_task", ["title": "x", "source": "jira", "external_id": "1"])
        #expect(e4)
        let r = try await rpc(s, "tools/call", ["name": "delete_task", "arguments": [:]])
        #expect(r["error"] != nil)
    }

    @Test func syncReportViaTool() async throws {
        let store = try TaskStore.inMemory()
        let s = MCPServer(store: store, token: testToken)
        _ = try await call(s, "upsert_task", ["source": "github", "external_id": "o/r#1", "title": "a"])
        _ = try await call(s, "upsert_task", ["source": "github", "external_id": "o/r#2", "title": "b"])
        let (r, _) = try await call(s, "sync_report", ["source": "github", "open_external_ids": ["o/r#1"]])
        #expect(r["closed_in_source"]?.array?.compactMap { $0["title"]?.string } == ["b"])
    }

    @Test func userActorNameIsNotSpoofable() async throws {
        let s = MCPServer(store: try TaskStore.inMemory(), token: testToken)
        #expect(s.agentName(header: "user", session: nil) == "agent:user")
    }
}

@Suite struct MCPHTTPTests {
    func post(_ port: UInt16, body: JSONValue, headers: [String: String]) async throws -> (Int, Data, [AnyHashable: Any]) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        req.httpMethod = "POST"
        req.httpBody = body.encoded()
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let h = resp as! HTTPURLResponse
        return (h.statusCode, data, h.allHeaderFields)
    }

    @Test func authAndOriginAreEnforced() async throws {
        let s = MCPServer(store: try TaskStore.inMemory(), token: testToken)
        let port = try s.start(port: 0)
        defer { s.stop() }
        let initMsg: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": "t"]]]

        let (noAuth, _, _) = try await post(port, body: initMsg, headers: [:])
        #expect(noAuth == 401)
        let (wrong, _, _) = try await post(port, body: initMsg, headers: ["Authorization": "Bearer " + String(repeating: "cd", count: 32)])
        #expect(wrong == 401)
        let (evil, _, _) = try await post(port, body: initMsg, headers: ["Authorization": "Bearer \(testToken)", "Origin": "https://evil.example"])
        #expect(evil == 403)

        let (ok, data, headers) = try await post(port, body: initMsg, headers: ["Authorization": "Bearer \(testToken)"])
        #expect(ok == 200)
        #expect(try JSONValue.parse(data)["result"]?["serverInfo"]?["name"]?.string == "totododo")
        let sid = try #require(headers["Mcp-Session-Id"] as? String ?? headers["mcp-session-id"] as? String)

        let (note, _, _) = try await post(port, body: ["jsonrpc": "2.0", "method": "notifications/initialized"],
                                          headers: ["Authorization": "Bearer \(testToken)", "Mcp-Session-Id": sid])
        #expect(note == 202)
        let (call, body, _) = try await post(port, body: ["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                                          "params": ["name": "upsert_task", "arguments": ["title": "over http"]]],
                                             headers: ["Authorization": "Bearer \(testToken)", "Mcp-Session-Id": sid])
        #expect(call == 200)
        #expect(try JSONValue.parse(body)["result"]?["structuredContent"]?["task"]?["created_by"]?.string == "t")
    }

    @Test func parserHandlesSplitRequests() {
        var buf = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 5\r\n\r\nab".utf8)
        guard case .incomplete = LoopbackHTTPServer.parse(&buf) else { Issue.record("expected incomplete"); return }
        buf.append(Data("cdePOST".utf8))
        guard case .request(let r) = LoopbackHTTPServer.parse(&buf) else { Issue.record("expected request"); return }
        #expect(String(decoding: r.body, as: UTF8.self) == "abcde")
        #expect(String(decoding: buf, as: UTF8.self) == "POST")
    }

    @Test func tokenFileIsPrivate() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tt-\(UUID().uuidString)/mcp-token")
        let t1 = try MCPToken.loadOrCreate(at: url)
        let t2 = try MCPToken.loadOrCreate(at: url)
        #expect(t1 == t2)
        #expect(t1.count == 64)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}

@Suite struct IntegrationsFilesTests {
    @Test func promptFilesMatchSource() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for p in AgentPrompts.all {
            let url = root.appendingPathComponent("integrations/\(p.name).md")
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text.contains(p.text), "integrations/\(p.name).md is stale: run `swift run ToToDoDo export-prompts integrations`")
        }
    }
}

@Suite struct BatchUpsertTests {
    @Test func batchIsIdempotentAndPerItem() async throws {
        let store = try TaskStore.inMemory()
        let s = MCPServer(store: store, token: testToken)
        let items: JSONValue = ["items": [
            ["source": "youtrack", "external_id": "A-1", "title": "one"],
            ["source": "youtrack", "external_id": "A-2", "title": "two"],
            ["source": "youtrack", "title": "broken: no external_id"],
        ]]
        let (r1, e1) = try await call(s, "upsert_tasks", items)
        #expect(!e1)
        #expect(r1["created"]?.int == 2)
        #expect(r1["failed"]?.int == 1)
        #expect(r1["results"]?.array?[2]["ok"]?.bool == false)
        let (r2, _) = try await call(s, "upsert_tasks", items)
        #expect(r2["created"]?.int == 0)
        #expect(r2["updated"]?.int == 2)
        #expect(try store.tasks().count == 2)
    }
}

@Suite struct MaterialToolTests {
    @Test func readAndSaveMinutes() async throws {
        let store = try TaskStore.inMemory()
        let s = MCPServer(store: store, token: testToken)
        let m = try store.createMaterial(body: "Транскрипт: договорились, что Юра проверит доступы до 15.12", hint: "Я — Юра")
        let (got, _) = try await call(s, "get_material", ["id": .string(m.id)])
        #expect(got["text"]?.string?.contains("договорились") == true)
        #expect(got["hint"]?.string == "Я — Юра")
        let (saved, e) = try await call(s, "save_minutes", ["id": .string(m.id), "minutes": "## Кратко\nДоступы", "title": "Доступы",
                                                            "action_items": [["text": "Проверить доступы", "owner": "Юра", "due": "2026-12-15", "mine": true]]])
        #expect(!e)
        #expect(saved["action_items"]?.int == 1)
        #expect(try store.tasks().isEmpty, "save_minutes never creates tasks")
        let after = try #require(try store.material(id: m.id))
        #expect(after.status == .done)
        #expect(after.items.first?.mine == true)
        #expect(after.items.first?.dueAt != nil)
        let (_, bad) = try await call(s, "save_minutes", ["id": .string(m.id), "minutes": "x", "action_items": [["text": "y", "due": "someday"]]])
        #expect(bad)
    }
}

@Suite struct GenericSourceTests {
    @Test func syncReportScopedByPrefix() async throws {
        let store = try TaskStore.inMemory()
        let s = MCPServer(store: store, token: testToken)
        _ = try await call(s, "upsert_tasks", ["items": [
            ["source": "other", "external_id": "mcp:nebius:a", "title": "n-a"],
            ["source": "other", "external_id": "mcp:nebius:b", "title": "n-b"],
            ["source": "other", "external_id": "mcp:meetings:x", "title": "m-x"],
        ]])
        let (_, err) = try await call(s, "sync_report", ["source": "other", "open_external_ids": []])
        #expect(err, "other without a prefix is refused")
        let (r, _) = try await call(s, "sync_report", ["source": "other", "external_id_prefix": "mcp:nebius:", "open_external_ids": ["mcp:nebius:a"]])
        #expect(r["closed_in_source"]?.array?.compactMap { $0["title"]?.string } == ["n-b"])
        let meetings = try #require(try store.task(source: .other, externalID: "mcp:meetings:x"))
        #expect(meetings.links.first?.closedInSourceAt == nil)
    }
}

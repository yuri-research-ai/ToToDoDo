import Foundation
import Testing
@testable import Core

final class Clock: @unchecked Sendable {
    var t = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ s: TimeInterval) { t = t.addingTimeInterval(s) }
}

func makeStore(clock: Clock = Clock()) throws -> TaskStore {
    let s = try TaskStore.inMemory()
    s.now = { clock.t }
    return s
}

@Suite struct FractionalIndexTests {
    @Test func betweenIsStrictlyBetween() {
        var keys = [FractionalIndex.initial]
        // Insert many times at the front, back and middle.
        for i in 0..<300 {
            switch i % 3 {
            case 0: keys.insert(FractionalIndex.before(keys.first), at: 0)
            case 1: keys.append(FractionalIndex.after(keys.last))
            default:
                let m = keys.count / 2
                keys.insert(FractionalIndex.between(keys[m - 1], keys[m]), at: m)
            }
        }
        #expect(keys == keys.sorted())
        #expect(Set(keys).count == keys.count)
        #expect(keys.allSatisfy { !$0.hasSuffix("0") })
    }

    @Test func adjacentDigits() {
        let k = FractionalIndex.between("A", "B")
        #expect(k > "A" && k < "B")
        let k2 = FractionalIndex.between("Az", "B")
        #expect(k2 > "Az" && k2 < "B")
        let k3 = FractionalIndex.between(nil, "1")
        #expect(k3 < "1" && !k3.isEmpty)
    }

    @Test func swiftAndSQLiteAgree() throws {
        let db = try Database(path: ":memory:")
        try db.exec("CREATE TABLE k (v TEXT)")
        var keys: [String] = [FractionalIndex.initial]
        for _ in 0..<50 { keys.append(FractionalIndex.between(keys.randomElement()!, nil)) }
        for k in keys { try db.run("INSERT INTO k VALUES (?)", k) }
        let fromDB = try db.query("SELECT v FROM k ORDER BY v").compactMap { $0["v"].string }
        #expect(fromDB == keys.sorted())
    }
}

@Suite struct SortingTests {
    @Test func defaultOrder() {
        let cal = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let yesterday = now.addingTimeInterval(-86400)
        let tomorrow = now.addingTimeInterval(86400 * 2)
        let a = TaskItem(id: "a", title: "p3 overdue", priority: 3, dueAt: yesterday, sortKey: "V")
        let b = TaskItem(id: "b", title: "p1 due today", priority: 1, dueAt: now, sortKey: "V")
        let c = TaskItem(id: "c", title: "p0", priority: 0, dueAt: tomorrow, sortKey: "V")
        let d = TaskItem(id: "d", title: "p2 key a", priority: 2, sortKey: "a")
        let e = TaskItem(id: "e", title: "p2 key B", priority: 2, sortKey: "B", createdAt: now)
        let f = TaskItem(id: "f", title: "p2 key B older", priority: 2, sortKey: "B", createdAt: now.addingTimeInterval(-10))
        let sorted = TaskSorter.sorted([d, e, f, c, b, a], now: now, calendar: cal).map(\.id)
        #expect(sorted == ["a", "b", "c", "f", "e", "d"])
    }

    @Test func doneTasksAreNotOverdue() {
        let now = Date()
        var t = TaskItem(title: "x", dueAt: now.addingTimeInterval(-3 * 86400))
        #expect(t.isOverdue(now: now))
        t.status = .done
        #expect(!t.isOverdue(now: now))
    }
}

@Suite struct StoreTests {
    @Test func createAndRead() throws {
        let s = try makeStore()
        let t = try s.create(TaskItem(title: "  Написать план  ", tags: ["#work", "work", "home"]))
        #expect(t.title == "Написать план")
        #expect(t.tags == ["work", "home"])
        #expect(t.status == .todo)
        let read = try s.task(id: t.id)
        #expect(read == t)
        #expect(throws: StoreError.self) { try s.create(TaskItem(title: "   ")) }
    }

    @Test func persistsAcrossReopen() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("tt-\(UUID().uuidString).sqlite").path
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
        let id: String
        do {
            let s = try TaskStore(path: path)
            id = try s.create(TaskItem(title: "survive"), links: [LinkDraft(source: .youtrack, externalID: "AB-1")]).id
        }
        let s2 = try TaskStore(path: path)
        let t = try #require(try s2.task(id: id))
        #expect(t.title == "survive")
        #expect(t.links.first?.externalID == "AB-1")
    }

    @Test func userPriorityLocksAgainstAgent() throws {
        let s = try makeStore()
        let t = try s.create(TaskItem(title: "x"))
        #expect(!t.priorityLocked)
        let r1 = try s.update(id: t.id, TaskPatch(priority: 1), actor: "claude")
        #expect(r1.task.priority == 1)
        #expect(!r1.task.priorityLocked)
        let r2 = try s.update(id: t.id, TaskPatch(priority: 0))
        #expect(r2.task.priorityLocked)
        let r3 = try s.update(id: t.id, TaskPatch(priority: 3), actor: "claude")
        #expect(r3.task.priority == 0)
        #expect(r3.ignored == ["priority"])
    }

    @Test func upsertIsIdempotent() throws {
        let s = try makeStore()
        let link = LinkDraft(source: .youtrack, externalID: "PRJ-7", url: "https://yt/PRJ-7", externalTitle: "Bug")
        let a = try s.upsert(link: link, title: "Fix bug", notes: nil, priority: 1, dueAt: nil, project: nil, tags: nil, status: nil, actor: "claude")
        #expect(a.created)
        #expect(a.task.status == .inbox)
        #expect(a.task.createdBy == "claude")
        let b = try s.upsert(link: link, title: "Fix bug (renamed)", notes: nil, priority: nil, dueAt: nil, project: nil, tags: nil, status: nil, actor: "claude")
        #expect(!b.created)
        #expect(b.task.id == a.task.id)
        #expect(b.task.title == "Fix bug (renamed)")
        #expect(try s.tasks().count == 1)
        // Without a link every call creates.
        _ = try s.upsert(link: nil, title: "free", notes: nil, priority: nil, dueAt: nil, project: nil, tags: nil, status: nil, actor: "claude")
        _ = try s.upsert(link: nil, title: "free", notes: nil, priority: nil, dueAt: nil, project: nil, tags: nil, status: nil, actor: "claude")
        #expect(try s.tasks().count == 3)
    }

    @Test func oneTaskMirrorsALink() throws {
        let s = try makeStore()
        let a = try s.create(TaskItem(title: "a"), links: [LinkDraft(source: .slack, externalID: "C1/123")])
        let b = try s.create(TaskItem(title: "b"))
        // A second task links it as related; the first stays the one found by the link.
        #expect(try s.addLink(taskID: b.id, LinkDraft(source: .slack, externalID: "C1/123")).links.first?.primary == false)
        #expect(try s.task(source: .slack, externalID: "C1/123")?.id == a.id)
        let a2 = try s.addLink(taskID: a.id, LinkDraft(source: .slack, externalID: "C1/123", externalTitle: "msg"))
        #expect(a2.links.count == 1)
        #expect(a2.links[0].externalTitle == "msg")
    }

    @Test func userCloseEnqueuesOutboxAfterDelay() throws {
        let clock = Clock()
        let s = try makeStore(clock: clock)
        let t = try s.create(TaskItem(title: "x"), links: [LinkDraft(source: .youtrack, externalID: "A-1"), LinkDraft(source: .github, externalID: "o/r#2")])
        try s.update(id: t.id, TaskPatch(status: .done))
        let all = try s.outbox()
        #expect(all.count == 2)
        #expect(all.allSatisfy { $0.action == .close && $0.state == .pending })
        // Hidden from agents during the undo window.
        #expect(try s.outbox(states: [.pending], includeDeferred: false).isEmpty)
        #expect(try s.claimOutbox(by: "claude").isEmpty)
        clock.advance(31)
        let claimed = try s.claimOutbox(by: "claude")
        #expect(claimed.count == 2)
        #expect(claimed.allSatisfy { $0.state == .claimed && $0.claimedBy == "claude" })
        // Second claim gets nothing.
        #expect(try s.claimOutbox(by: "claude").isEmpty)
        let done = try s.ackOutbox(id: claimed[0].id, success: true, by: "claude")
        #expect(done.state == .done)
        let failed = try s.ackOutbox(id: claimed[1].id, success: false, error: "403", by: "claude")
        #expect(failed.state == .failed)
        #expect(failed.error == "403")
        let task = try #require(try s.task(id: t.id))
        #expect(task.links.first(where: { $0.id == claimed[0].linkID })?.closedInSourceAt != nil)
        try s.retryOutbox(id: failed.id)
        #expect(try s.outbox(states: [.pending]).count == 1)
    }

    @Test func agentCloseDoesNotEnqueue() throws {
        let s = try makeStore()
        let t = try s.create(TaskItem(title: "x"), links: [LinkDraft(source: .youtrack, externalID: "A-1")], actor: "claude")
        try s.update(id: t.id, TaskPatch(status: .done), actor: "claude")
        #expect(try s.outbox().isEmpty)
        #expect(try s.task(id: t.id)?.completedBy == "claude")
    }

    @Test func reopenCancelsPendingClose() throws {
        let s = try makeStore()
        let t = try s.create(TaskItem(title: "x"), links: [LinkDraft(source: .youtrack, externalID: "A-1")])
        try s.update(id: t.id, TaskPatch(status: .done))
        #expect(try s.outbox().count == 1)
        try s.update(id: t.id, TaskPatch(status: .todo))
        #expect(try s.outbox().isEmpty)
    }

    @Test func reopenAfterCloseRanEnqueuesReopen() throws {
        let clock = Clock()
        let s = try makeStore(clock: clock)
        let t = try s.create(TaskItem(title: "x"), links: [LinkDraft(source: .youtrack, externalID: "A-1")])
        try s.update(id: t.id, TaskPatch(status: .done))
        clock.advance(60)
        let c = try s.claimOutbox(by: "claude")
        try s.ackOutbox(id: c[0].id, success: true, by: "claude")
        try s.update(id: t.id, TaskPatch(status: .todo))
        let pending = try s.outbox(states: [.pending])
        #expect(pending.map(\.action) == [.reopen])
    }

    @Test func undoRevertsLastUserAction() throws {
        let s = try makeStore()
        let t = try s.create(TaskItem(title: "x"), links: [LinkDraft(source: .youtrack, externalID: "A-1")])
        try s.update(id: t.id, TaskPatch(title: "renamed"))
        try s.update(id: t.id, TaskPatch(status: .done))
        #expect(try s.outbox().count == 1)

        try s.undoLast()
        var cur = try #require(try s.task(id: t.id))
        #expect(cur.status == .todo)
        #expect(cur.title == "renamed")
        #expect(try s.outbox().isEmpty, "pending close is dropped on undo")

        try s.undoLast()
        cur = try #require(try s.task(id: t.id))
        #expect(cur.title == "x")

        try s.undoLast()
        #expect(try s.task(id: t.id) == nil, "undo of creation removes the task")
        #expect(try s.undoLast() == nil)
    }

    @Test func undoIgnoresAgentChanges() throws {
        let s = try makeStore()
        let t = try s.create(TaskItem(title: "mine"))
        _ = try s.upsert(link: nil, title: "agent's", notes: nil, priority: nil, dueAt: nil, project: nil, tags: nil, status: nil, actor: "claude")
        try s.undoLast()
        #expect(try s.task(id: t.id) == nil)
        #expect(try s.tasks().count == 1)
    }

    @Test func undoMultiSelectAsOneStep() throws {
        let s = try makeStore()
        let a = try s.create(TaskItem(title: "a"))
        let b = try s.create(TaskItem(title: "b"))
        try s.updateMany(ids: [a.id, b.id], TaskPatch(today: true))
        #expect(try s.tasks().allSatisfy(\.today))
        try s.undoLast()
        #expect(try s.tasks().allSatisfy { !$0.today })
    }

    @Test func moveBetweenNeighboursAndGroups() throws {
        let s = try makeStore()
        let a = try s.create(TaskItem(title: "a"))
        let b = try s.create(TaskItem(title: "b"))
        let c = try s.create(TaskItem(title: "c"))
        #expect(try s.tasks().map(\.title) == ["a", "b", "c"])
        try s.move(id: c.id, priority: 2, after: a.id, before: b.id)
        #expect(try s.tasks().map(\.title) == ["a", "c", "b"])
        try s.move(id: b.id, priority: 0, after: nil, before: nil)
        let moved = try #require(try s.task(id: b.id))
        #expect(moved.priority == 0)
        #expect(moved.priorityLocked)
        #expect(try s.tasks().map(\.title) == ["b", "a", "c"])
    }

    @Test func syncReportMarksMissingAsClosedInSource() throws {
        let s = try makeStore()
        let a = try s.upsert(link: LinkDraft(source: .youtrack, externalID: "A-1"), title: "a", notes: nil, priority: nil, dueAt: nil, project: nil, tags: nil, status: nil, actor: "claude").task
        let b = try s.upsert(link: LinkDraft(source: .youtrack, externalID: "A-2"), title: "b", notes: nil, priority: nil, dueAt: nil, project: nil, tags: nil, status: nil, actor: "claude").task
        _ = try s.upsert(link: LinkDraft(source: .slack, externalID: "S-1"), title: "s", notes: nil, priority: nil, dueAt: nil, project: nil, tags: nil, status: nil, actor: "claude")
        let affected = try s.syncReport(source: .youtrack, openExternalIDs: ["A-1"], actor: "claude")
        #expect(affected.map(\.id) == [b.id])
        #expect(try s.task(id: b.id)?.links.first?.closedInSourceAt != nil)
        #expect(try s.task(id: a.id)?.links.first?.closedInSourceAt == nil)
        #expect(try s.sourceSyncTimes()[.youtrack] != nil)
        // Closing it in the app afterwards does not ask the agent to close it again.
        try s.update(id: b.id, TaskPatch(status: .done))
        #expect(try s.outbox().isEmpty)
    }

    @Test func filters() throws {
        let clock = Clock()
        let s = try makeStore(clock: clock)
        _ = try s.create(TaskItem(title: "today", today: true))
        _ = try s.create(TaskItem(title: "overdue", dueAt: clock.t.addingTimeInterval(-3 * 86400)))
        _ = try s.create(TaskItem(title: "done", status: .done))
        _ = try s.create(TaskItem(title: "proj", project: "Alpha", tags: ["x"]), links: [LinkDraft(source: .github, externalID: "o/r#1", externalTitle: "Needle")])
        #expect(try s.tasks(.open).count == 3)
        #expect(Set(try s.tasks(TaskFilter(todayOnly: true)).map(\.title)) == ["today", "overdue"])
        #expect(try s.tasks(TaskFilter(overdueOnly: true)).map(\.title) == ["overdue"])
        #expect(try s.tasks(TaskFilter(source: .github)).map(\.title) == ["proj"])
        #expect(try s.tasks(TaskFilter(text: "needle")).map(\.title) == ["proj"])
        #expect(try s.tasks(TaskFilter(project: "Alpha")).map(\.title) == ["proj"])
        #expect(try s.tasks(TaskFilter(tag: "x")).map(\.title) == ["proj"])
        #expect(try s.tasks(TaskFilter(statuses: [.done])).map(\.title) == ["done"])
    }

    @Test func observersAreNotified() throws {
        let s = try makeStore()
        final class Counter: @unchecked Sendable { var n = 0 }
        let c = Counter()
        s.observe { c.n += 1 }
        _ = try s.create(TaskItem(title: "a"))
        #expect(c.n >= 1)
    }

    @Test func staleClaimsRequeue() throws {
        let clock = Clock()
        let s = try makeStore(clock: clock)
        let t = try s.create(TaskItem(title: "x"), links: [LinkDraft(source: .youtrack, externalID: "A-1")])
        try s.update(id: t.id, TaskPatch(status: .done))
        clock.advance(60)
        _ = try s.claimOutbox(by: "claude")
        clock.advance(3600)
        try s.requeueStaleClaims(olderThan: 1800)
        #expect(try s.outbox(states: [.pending]).count == 1)
    }

    @Test func agentRuns() throws {
        let s = try makeStore()
        var r = AgentRunRecord(id: "r1", profile: "claude", trigger: "manual", prompt: "p", command: "claude -p", status: .running,
                               createdAt: Date(), startedAt: Date(), finishedAt: nil, exitCode: nil, logTail: "", traceID: "t", error: nil)
        try s.saveRun(r)
        r.status = .succeeded
        r.exitCode = 0
        try s.saveRun(r)
        #expect(try s.runs().first?.status == .succeeded)
        r.id = "r2"
        r.status = .running
        try s.saveRun(r)
        try s.failInterruptedRuns()
        #expect(try s.runs().first(where: { $0.id == "r2" })?.status == .failed)
    }
}

@Suite struct TaskKindTests {
    @Test func defaultsFilterAndPatch() throws {
        let store = try makeStore()
        let a = try store.create(TaskItem(title: "routine"))
        #expect(a.kind == .bau)
        let b = try store.create(TaskItem(title: "explore", kind: .research))
        #expect(try store.tasks(TaskFilter(kind: .research)).map(\.id) == [b.id])
        _ = try store.update(id: a.id, TaskPatch(kind: .research))
        #expect(try store.task(id: a.id)?.kind == .research)
    }

    @Test func oldSnapshotsDecodeAsBaU() throws {
        var t = TaskItem(title: "x", kind: .research)
        t.links = []
        let e = JSONEncoder()
        var obj = try JSONSerialization.jsonObject(with: e.encode(t)) as! [String: Any]
        obj.removeValue(forKey: "kind")
        let old = try JSONDecoder().decode(TaskItem.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.kind == .bau)
    }
}

@Suite struct StartDateTests {
    @Test func startPutsTaskInToday() throws {
        let store = try makeStore()
        let cal = Calendar.current
        let now = Date()
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let t = try store.create(TaskItem(title: "later", startAt: tomorrow))
        #expect(!t.isInToday(now: now))
        #expect(t.isInToday(now: tomorrow.addingTimeInterval(3600)))
        _ = try store.update(id: t.id, TaskPatch(startAt: .some(cal.startOfDay(for: now))))
        #expect(try store.task(id: t.id)!.isInToday(now: now))
        _ = try store.update(id: t.id, TaskPatch(startAt: .some(nil)))
        #expect(try store.task(id: t.id)?.startAt == nil)
    }
}

@Suite struct RelatedLinkTests {
    @Test func severalTasksLinkOneIssue() throws {
        let store = try makeStore()
        let parent = try store.upsert(link: LinkDraft(source: .youtrack, externalID: "IS-163"), title: "Parent", notes: nil, priority: nil,
                                      dueAt: nil, project: nil, tags: nil, status: nil, actor: "agent").task
        let sub1 = try store.create(TaskItem(title: "step 1"), links: [LinkDraft(source: .youtrack, externalID: "IS-163")])
        var sub2 = try store.create(TaskItem(title: "step 2"))
        sub2 = try store.addLink(taskID: sub2.id, LinkDraft(source: .youtrack, externalID: "IS-163"))
        #expect(parent.links.first?.primary == true)
        #expect(sub1.links.first?.primary == false)
        #expect(sub2.links.first?.primary == false)

        // Sync finds and updates only the primary task.
        let r = try store.upsert(link: LinkDraft(source: .youtrack, externalID: "IS-163"), title: "Parent renamed", notes: nil, priority: nil,
                                 dueAt: nil, project: nil, tags: nil, status: nil, actor: "agent")
        #expect(!r.created && r.task.id == parent.id)
        #expect(try store.task(id: sub1.id)?.title == "step 1")

        // Closing a subtask does not ask to close the issue; closing the parent does.
        _ = try store.update(id: sub1.id, TaskPatch(status: .done))
        #expect(try store.outbox(taskID: sub1.id).isEmpty)
        _ = try store.update(id: parent.id, TaskPatch(status: .done))
        #expect(try store.outbox(taskID: parent.id).map(\.action) == [.close])

        // The issue disappearing from the source touches only the primary.
        let affected = try store.syncReport(source: .youtrack, openExternalIDs: [], actor: "agent")
        #expect(!affected.contains { $0.id == sub2.id })
        #expect(try store.task(id: sub2.id)?.links.first?.closedInSourceAt == nil)
    }

    @Test func migratesV4Links() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("tt-\(UUID().uuidString).sqlite").path
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
        do {
            let db = try Database(path: path)
            try db.exec(TaskStore.schemaV1)
            try db.exec(TaskStore.schemaV2)
            try db.exec("ALTER TABLE tasks ADD COLUMN kind TEXT NOT NULL DEFAULT 'bau'; ALTER TABLE tasks ADD COLUMN start_at REAL;")
            try db.setUserVersion(4)
            _ = try db.run("INSERT INTO tasks (id, title, notes, status, priority, priority_locked, today, sort_key, tags, created_by, created_at, updated_at) VALUES ('t1','old','', 'todo', 2, 0, 0, 'm', '[]', 'user', 0, 0)")
            _ = try db.run("INSERT INTO task_links (id, task_id, source, external_id) VALUES ('l1','t1','youtrack','IS-1')")
        }
        let s = try TaskStore(path: path)
        let t = try #require(try s.task(source: .youtrack, externalID: "IS-1"))
        #expect(t.id == "t1" && t.links.first?.primary == true)
        let sub = try s.create(TaskItem(title: "sub"), links: [LinkDraft(source: .youtrack, externalID: "IS-1")])
        #expect(sub.links.first?.primary == false)
    }
}

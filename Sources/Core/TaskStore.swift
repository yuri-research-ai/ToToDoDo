import Foundation

public struct TaskFilter: Sendable, Equatable {
    public var statuses: Set<TaskStatus>?
    public var source: LinkSource?
    public var todayOnly = false
    public var overdueOnly = false
    public var text: String?
    public var project: String?
    public var tag: String?
    public var kind: TaskKind?
    public var limit: Int?

    public init(statuses: Set<TaskStatus>? = nil, source: LinkSource? = nil, todayOnly: Bool = false, overdueOnly: Bool = false,
                text: String? = nil, project: String? = nil, tag: String? = nil, kind: TaskKind? = nil, limit: Int? = nil) {
        self.kind = kind
        self.statuses = statuses
        self.source = source
        self.todayOnly = todayOnly
        self.overdueOnly = overdueOnly
        self.text = text
        self.project = project
        self.tag = tag
        self.limit = limit
    }

    public static let open = TaskFilter(statuses: Set(TaskStatus.allCases.filter(\.isOpen)))
}

public struct LinkDraft: Sendable, Equatable, Codable {
    public var source: LinkSource
    public var externalID: String
    public var url: String?
    public var externalTitle: String?
    public var externalStatus: String?

    public init(source: LinkSource, externalID: String, url: String? = nil, externalTitle: String? = nil, externalStatus: String? = nil) {
        self.source = source
        self.externalID = externalID
        self.url = url
        self.externalTitle = externalTitle
        self.externalStatus = externalStatus
    }
}

public enum StoreError: Error, CustomStringConvertible, Equatable {
    case notFound(String)
    case invalid(String)
    case conflict(String)

    public var description: String {
        switch self {
        case .notFound(let s): "not found: \(s)"
        case .invalid(let s): "invalid: \(s)"
        case .conflict(let s): "conflict: \(s)"
        }
    }
}

public struct UpsertResult: Sendable {
    public var task: TaskItem
    public var created: Bool
    /// Fields the caller asked to change but which were kept (e.g. a locked priority).
    public var ignored: [String]
}

public struct UpdateResult: Sendable {
    public var task: TaskItem
    public var ignored: [String]
}

/// The single owner of the SQLite database. All methods are thread-safe and
/// may be called from the UI and the MCP server concurrently.
public final class TaskStore: @unchecked Sendable {
    public static let userActor = "user"
    /// Undo window: outbox rows from a UI action stay invisible to agents this long.
    public var outboxDelay: TimeInterval = 30

    let db: Database
    private let lock = NSRecursiveLock()
    private var observers: [UUID: @Sendable () -> Void] = [:]
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
    public var now: @Sendable () -> Date = { Date() }

    public init(path: String) throws {
        db = try Database(path: path)
        try migrate()
        Log.shared.info(.db, "opened", ["path": .string(path), "schema": .int(db.userVersion)])
    }

    public static func inMemory() throws -> TaskStore { try TaskStore(path: ":memory:") }

    // MARK: - Observation

    @discardableResult
    public func observe(_ f: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        locked { observers[id] = f }
        return id
    }

    public func removeObserver(_ id: UUID) { locked { observers[id] = nil } }

    private func notify() {
        let fs = locked { Array(observers.values) }
        for f in fs { f() }
    }

    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Runs `body` in a transaction and notifies observers after commit.
    @discardableResult
    func write<T>(_ op: String, _ body: () throws -> T) throws -> T {
        let r: T
        do {
            r = try locked { try db.transaction(body) }
        } catch {
            Log.shared.error(.db, "write failed", ["op": .string(op), "error": .string("\(error)")])
            throw error
        }
        notify()
        return r
    }

    // MARK: - Schema

    static let schemaV1 = """
    CREATE TABLE tasks (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      notes TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL,
      priority INTEGER NOT NULL DEFAULT 2,
      priority_locked INTEGER NOT NULL DEFAULT 0,
      today INTEGER NOT NULL DEFAULT 0,
      due_at REAL,
      sort_key TEXT NOT NULL,
      project TEXT,
      tags TEXT NOT NULL DEFAULT '[]',
      created_by TEXT NOT NULL,
      created_at REAL NOT NULL,
      updated_at REAL NOT NULL,
      completed_at REAL,
      completed_by TEXT
    );
    CREATE INDEX tasks_status ON tasks(status);
    CREATE TABLE task_links (
      id TEXT PRIMARY KEY,
      task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
      source TEXT NOT NULL,
      external_id TEXT NOT NULL,
      url TEXT,
      external_title TEXT,
      external_status TEXT,
      last_seen_at REAL,
      closed_in_source_at REAL,
      UNIQUE(source, external_id)
    );
    CREATE INDEX task_links_task ON task_links(task_id);
    CREATE TABLE outbox (
      id TEXT PRIMARY KEY,
      task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
      link_id TEXT NOT NULL,
      action TEXT NOT NULL,
      state TEXT NOT NULL,
      payload TEXT,
      claimed_by TEXT,
      error TEXT,
      trace_id TEXT,
      created_at REAL NOT NULL,
      updated_at REAL NOT NULL,
      not_before REAL NOT NULL
    );
    CREATE INDEX outbox_state ON outbox(state);
    CREATE TABLE agent_runs (
      id TEXT PRIMARY KEY,
      profile TEXT NOT NULL,
      trigger TEXT NOT NULL,
      prompt TEXT NOT NULL,
      command TEXT NOT NULL,
      status TEXT NOT NULL,
      created_at REAL NOT NULL,
      started_at REAL,
      finished_at REAL,
      exit_code INTEGER,
      log_tail TEXT NOT NULL DEFAULT '',
      trace_id TEXT,
      error TEXT
    );
    CREATE TABLE events (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      task_id TEXT,
      actor TEXT NOT NULL,
      kind TEXT NOT NULL,
      summary TEXT NOT NULL DEFAULT '',
      before_json TEXT,
      after_json TEXT,
      trace_id TEXT,
      created_at REAL NOT NULL,
      undone INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX events_task ON events(task_id);
    CREATE INDEX events_trace ON events(trace_id);
    CREATE TABLE sources (
      source TEXT PRIMARY KEY,
      last_sync_at REAL
    );
    """

    /// One primary link per external item; any number of related links.
    static let schemaV5 = """
    CREATE TABLE task_links_v5 (
      id TEXT PRIMARY KEY,
      task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
      source TEXT NOT NULL,
      external_id TEXT NOT NULL,
      url TEXT,
      external_title TEXT,
      external_status TEXT,
      last_seen_at REAL,
      closed_in_source_at REAL,
      is_primary INTEGER NOT NULL DEFAULT 1
    );
    INSERT INTO task_links_v5 (id, task_id, source, external_id, url, external_title, external_status, last_seen_at, closed_in_source_at, is_primary)
      SELECT id, task_id, source, external_id, url, external_title, external_status, last_seen_at, closed_in_source_at, 1
      FROM task_links ORDER BY rowid;
    DROP TABLE task_links;
    ALTER TABLE task_links_v5 RENAME TO task_links;
    CREATE INDEX task_links_task ON task_links(task_id);
    CREATE INDEX task_links_ext ON task_links(source, external_id);
    CREATE UNIQUE INDEX task_links_primary ON task_links(source, external_id) WHERE is_primary = 1;
    """

    private func migrate() throws {
        try locked {
            let v = db.userVersion
            if v < 1 {
                try db.transaction {
                    try db.exec(Self.schemaV1)
                    try db.setUserVersion(1)
                }
                Log.shared.info(.db, "migrated", ["from": .int(v), "to": 1])
            }
            if db.userVersion < 2 {
                try db.transaction {
                    try db.exec(Self.schemaV2)
                    try db.setUserVersion(2)
                }
                Log.shared.info(.db, "migrated", ["from": 1, "to": 2])
            }
            if db.userVersion < 3 {
                try db.transaction {
                    try db.exec("ALTER TABLE tasks ADD COLUMN kind TEXT NOT NULL DEFAULT 'bau';")
                    try db.setUserVersion(3)
                }
                Log.shared.info(.db, "migrated", ["from": 2, "to": 3])
            }
            if db.userVersion < 4 {
                try db.transaction {
                    try db.exec("ALTER TABLE tasks ADD COLUMN start_at REAL;")
                    try db.setUserVersion(4)
                }
                Log.shared.info(.db, "migrated", ["from": 3, "to": 4])
            }
            if db.userVersion < 5 {
                try db.transaction {
                    try db.exec(Self.schemaV5)
                    try db.setUserVersion(5)
                }
                Log.shared.info(.db, "migrated", ["from": 4, "to": 5])
            }
        }
    }

    // MARK: - Decoding

    private func decodeTask(_ r: Row, links: [TaskLink]) -> TaskItem {
        let tags = (r["tags"].string.flatMap { try? decoder.decode([String].self, from: Data($0.utf8)) }) ?? []
        return TaskItem(
            id: r["id"].string ?? "",
            title: r["title"].string ?? "",
            notes: r["notes"].string ?? "",
            status: TaskStatus(rawValue: r["status"].string ?? "") ?? .todo,
            priority: r["priority"].int ?? 2,
            priorityLocked: r["priority_locked"].bool,
            today: r["today"].bool,
            dueAt: r["due_at"].date,
            sortKey: r["sort_key"].string ?? FractionalIndex.initial,
            project: r["project"].string,
            tags: tags,
            createdBy: r["created_by"].string ?? "user",
            createdAt: r["created_at"].date ?? Date(timeIntervalSince1970: 0),
            updatedAt: r["updated_at"].date ?? Date(timeIntervalSince1970: 0),
            completedAt: r["completed_at"].date,
            completedBy: r["completed_by"].string,
            links: links,
            kind: TaskKind(rawValue: r["kind"].string ?? "") ?? .bau,
            startAt: r["start_at"].date
        )
    }

    private func decodeLink(_ r: Row) -> TaskLink {
        TaskLink(
            id: r["id"].string ?? "",
            taskID: r["task_id"].string ?? "",
            source: LinkSource(rawValue: r["source"].string ?? "") ?? .other,
            externalID: r["external_id"].string ?? "",
            url: r["url"].string,
            externalTitle: r["external_title"].string,
            externalStatus: r["external_status"].string,
            lastSeenAt: r["last_seen_at"].date,
            closedInSourceAt: r["closed_in_source_at"].date,
            primary: r["is_primary"].int.map { $0 != 0 } ?? true
        )
    }

    private func decodeOutbox(_ r: Row) -> OutboxItem {
        OutboxItem(
            id: r["id"].string ?? "",
            taskID: r["task_id"].string ?? "",
            linkID: r["link_id"].string ?? "",
            action: OutboxAction(rawValue: r["action"].string ?? "") ?? .close,
            state: OutboxState(rawValue: r["state"].string ?? "") ?? .pending,
            payload: r["payload"].string,
            claimedBy: r["claimed_by"].string,
            error: r["error"].string,
            traceID: r["trace_id"].string,
            createdAt: r["created_at"].date ?? Date(),
            updatedAt: r["updated_at"].date ?? Date(),
            notBefore: r["not_before"].date ?? Date()
        )
    }

    // MARK: - Reads

    public func task(id: String) throws -> TaskItem? {
        try locked {
            guard let r = try db.query("SELECT * FROM tasks WHERE id = ?", id).first else { return nil }
            let links = try db.query("SELECT * FROM task_links WHERE task_id = ? ORDER BY rowid", id).map(decodeLink)
            return decodeTask(r, links: links)
        }
    }

    public func task(source: LinkSource, externalID: String) throws -> TaskItem? {
        let tid: String? = try locked {
            try db.query("SELECT task_id FROM task_links WHERE source = ? AND external_id = ? AND is_primary = 1", source.rawValue, externalID)
                .first?["task_id"].string
        }
        guard let tid else { return nil }
        return try task(id: tid)
    }

    public func tasks(_ f: TaskFilter = TaskFilter()) throws -> [TaskItem] {
        let all: [TaskItem] = try locked {
            var sql = "SELECT * FROM tasks"
            var args: [SQLConvertible] = []
            if let st = f.statuses {
                if st.isEmpty { return [] }
                sql += " WHERE status IN (" + st.map { _ in "?" }.joined(separator: ",") + ")"
                args += st.map(\.rawValue).sorted()
            }
            let rows = try db.query(sql, args)
            var linksByTask: [String: [TaskLink]] = [:]
            for l in try db.query("SELECT * FROM task_links ORDER BY rowid").map(decodeLink) {
                linksByTask[l.taskID, default: []].append(l)
            }
            return rows.map { decodeTask($0, links: linksByTask[$0["id"].string ?? ""] ?? []) }
        }
        let now = self.now()
        var out = all.filter { t in
            if let s = f.source, !t.links.contains(where: { $0.source == s }) { return false }
            if f.todayOnly, !t.isInToday(now: now) { return false }
            if f.overdueOnly, !t.isOverdue(now: now) { return false }
            if let p = f.project, t.project != p { return false }
            if let tag = f.tag, !t.tags.contains(tag) { return false }
            if let k = f.kind, t.kind != k { return false }
            if let q = f.text?.trimmingCharacters(in: .whitespaces), !q.isEmpty {
                let hay = ([t.title, t.notes, t.project ?? ""] + t.tags + t.links.flatMap { [$0.externalID, $0.externalTitle ?? ""] })
                if !hay.contains(where: { $0.localizedCaseInsensitiveContains(q) }) { return false }
            }
            return true
        }
        out = TaskSorter.sorted(out, now: now)
        if let l = f.limit { out = Array(out.prefix(l)) }
        return out
    }

    public func events(taskID: String? = nil, limit: Int = 100) throws -> [TaskEvent] {
        try locked {
            let rows = taskID == nil
                ? try db.query("SELECT * FROM events ORDER BY id DESC LIMIT ?", limit)
                : try db.query("SELECT * FROM events WHERE task_id = ? ORDER BY id DESC LIMIT ?", taskID!, limit)
            return rows.map { r in
                TaskEvent(id: Int64(r["id"].int ?? 0), taskID: r["task_id"].string, actor: r["actor"].string ?? "",
                          kind: r["kind"].string ?? "", summary: r["summary"].string ?? "", traceID: r["trace_id"].string,
                          createdAt: r["created_at"].date ?? Date(), undone: r["undone"].bool)
            }
        }
    }

    public func sourceSyncTimes() throws -> [LinkSource: Date] {
        try locked {
            var out: [LinkSource: Date] = [:]
            for r in try db.query("SELECT * FROM sources") {
                if let s = LinkSource(rawValue: r["source"].string ?? ""), let d = r["last_sync_at"].date { out[s] = d }
            }
            return out
        }
    }

    // MARK: - Internal writes (call inside a transaction)

    private func json(_ t: TaskItem?) -> String? {
        guard let t else { return nil }
        return String(decoding: (try? encoder.encode(t)) ?? Data(), as: UTF8.self)
    }

    private func insertRow(_ t: TaskItem) throws {
        try db.run("""
            INSERT INTO tasks (id, title, notes, status, priority, priority_locked, today, due_at, sort_key, project, tags,
                               created_by, created_at, updated_at, completed_at, completed_by, kind, start_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [t.id, t.title, t.notes, t.status.rawValue, t.priority, t.priorityLocked, t.today, t.dueAt, t.sortKey,
                  t.project, tagsJSON(t.tags), t.createdBy, t.createdAt, t.updatedAt, t.completedAt, t.completedBy, t.kind.rawValue, t.startAt])
    }

    private func writeRow(_ t: TaskItem) throws {
        try db.run("""
            UPDATE tasks SET title=?, notes=?, status=?, priority=?, priority_locked=?, today=?, due_at=?, sort_key=?, project=?,
                             tags=?, updated_at=?, completed_at=?, completed_by=?, kind=?, start_at=? WHERE id=?
            """, [t.title, t.notes, t.status.rawValue, t.priority, t.priorityLocked, t.today, t.dueAt, t.sortKey, t.project,
                  tagsJSON(t.tags), t.updatedAt, t.completedAt, t.completedBy, t.kind.rawValue, t.startAt, t.id])
    }

    private func tagsJSON(_ tags: [String]) -> String {
        String(decoding: (try? encoder.encode(tags)) ?? Data("[]".utf8), as: UTF8.self)
    }

    private func insertLink(_ l: TaskLink) throws {
        try db.run("""
            INSERT INTO task_links (id, task_id, source, external_id, url, external_title, external_status, last_seen_at, closed_in_source_at, is_primary)
            VALUES (?,?,?,?,?,?,?,?,?,?)
            """, [l.id, l.taskID, l.source.rawValue, l.externalID, l.url, l.externalTitle, l.externalStatus, l.lastSeenAt, l.closedInSourceAt,
                  l.primary])
    }

    private func primaryExists(_ source: LinkSource, _ externalID: String) throws -> Bool {
        try !db.query("SELECT 1 FROM task_links WHERE source = ? AND external_id = ? AND is_primary = 1", source.rawValue, externalID).isEmpty
    }

    private func writeLink(_ l: TaskLink) throws {
        try db.run("""
            UPDATE task_links SET task_id=?, url=?, external_title=?, external_status=?, last_seen_at=?, closed_in_source_at=? WHERE id=?
            """, [l.taskID, l.url, l.externalTitle, l.externalStatus, l.lastSeenAt, l.closedInSourceAt, l.id])
    }

    private func record(_ kind: String, task: String?, actor: String, before: TaskItem?, after: TaskItem?, summary: String, trace: String?) throws {
        try db.run("""
            INSERT INTO events (task_id, actor, kind, summary, before_json, after_json, trace_id, created_at) VALUES (?,?,?,?,?,?,?,?)
            """, [task, actor, kind, summary, json(before), json(after), trace, now()])
    }

    private func lastSortKey(priority: Int) throws -> String? {
        try db.query("SELECT MAX(sort_key) AS k FROM tasks WHERE priority = ?", priority).first?["k"].string
    }

    private func firstSortKey(priority: Int) throws -> String? {
        try db.query("SELECT MIN(sort_key) AS k FROM tasks WHERE priority = ?", priority).first?["k"].string
    }

    private func enqueue(_ action: OutboxAction, task: TaskItem, link: TaskLink, trace: String?, payload: String? = nil) throws {
        let t = now()
        let id = ULID.make()
        try db.run("""
            INSERT INTO outbox (id, task_id, link_id, action, state, payload, trace_id, created_at, updated_at, not_before)
            VALUES (?,?,?,?,?,?,?,?,?,?)
            """, [id, task.id, link.id, action.rawValue, OutboxState.pending.rawValue, payload, trace, t, t, t.addingTimeInterval(outboxDelay)])
        Log.shared.info(.outbox, "enqueued", ["id": .string(id), "action": .string(action.rawValue), "task": .string(task.id),
                                               "source": .string(link.source.rawValue), "external_id": .string(link.externalID)], trace: trace)
    }

    /// Side effects of a user-driven status change on the source systems.
    private func outboxForStatusChange(before: TaskItem, after: TaskItem, actor: String, trace: String?) throws {
        guard actor == Self.userActor, before.status.isOpen != after.status.isOpen else { return }
        // Related links (subtasks of an item) never close or reopen it.
        for link in after.links where link.primary {
            if !after.status.isOpen {
                // Closing: cancel a pending reopen, otherwise ask to close in the source.
                let n = try db.run("DELETE FROM outbox WHERE link_id = ? AND action = 'reopen' AND state = 'pending'", link.id)
                if n == 0, link.closedInSourceAt == nil {
                    try enqueue(.close, task: after, link: link, trace: trace)
                }
            } else {
                // Reopening: cancel a close that hasn't been picked up; reopen one that ran.
                let n = try db.run("DELETE FROM outbox WHERE link_id = ? AND action = 'close' AND state IN ('pending','failed')", link.id)
                if n > 0 {
                    Log.shared.info(.outbox, "cancelled pending close", ["link": .string(link.id)], trace: trace)
                }
                let closedByUs = try db.query("SELECT 1 FROM outbox WHERE link_id = ? AND action = 'close' AND state IN ('claimed','done') LIMIT 1", link.id)
                if !closedByUs.isEmpty {
                    try enqueue(.reopen, task: after, link: link, trace: trace)
                }
            }
        }
    }

    private func apply(_ p: TaskPatch, to t: inout TaskItem, actor: String, ignored: inout [String]) throws {
        if let v = p.title {
            let s = v.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { throw StoreError.invalid("title is empty") }
            t.title = s
        }
        if let v = p.notes { t.notes = v }
        if let v = p.priority {
            guard (0...3).contains(v) else { throw StoreError.invalid("priority must be 0...3") }
            if actor != Self.userActor && t.priorityLocked && v != t.priority {
                ignored.append("priority")
            } else {
                t.priority = v
                if actor == Self.userActor { t.priorityLocked = true }
            }
        }
        if let v = p.priorityLocked { t.priorityLocked = v }
        if let v = p.today { t.today = v }
        if let v = p.dueAt { t.dueAt = v }
        if let v = p.sortKey { t.sortKey = v }
        if let v = p.project { t.project = v?.trimmingCharacters(in: .whitespaces).nilIfEmpty }
        if let v = p.tags { t.tags = Self.normalizeTags(v) }
        if let v = p.kind { t.kind = v }
        if let v = p.startAt { t.startAt = v }
        if let v = p.status, v != t.status {
            let wasOpen = t.status.isOpen
            t.status = v
            if !v.isOpen && wasOpen {
                t.completedAt = now()
                t.completedBy = actor
                t.today = false
            } else if v.isOpen && !wasOpen {
                t.completedAt = nil
                t.completedBy = nil
            }
        }
        if let v = p.completedAt, !t.status.isOpen {
            guard v <= now() else { throw StoreError.invalid("completed_at is in the future") }
            t.completedAt = v
        }
    }

    static func normalizeTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.compactMap { raw in
            let s = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            guard !s.isEmpty, seen.insert(s.lowercased()).inserted else { return nil }
            return s
        }
    }

    private func load(_ id: String) throws -> TaskItem {
        guard let t = try task(id: id) else { throw StoreError.notFound("task \(id)") }
        return t
    }

    private static func describe(_ p: TaskPatch, before: TaskItem, after: TaskItem) -> String {
        var parts: [String] = []
        if before.title != after.title { parts.append("title") }
        if before.notes != after.notes { parts.append("notes") }
        if before.status != after.status { parts.append("status: \(after.status.title)") }
        if before.priority != after.priority { parts.append("priority: P\(after.priority)") }
        if before.startAt != after.startAt { parts.append(after.startAt == nil ? "start cleared" : "start date") }
        if before.kind != after.kind { parts.append("moved to \(after.kind.title)") }
        if before.today != after.today { parts.append(after.today ? "added to Today" : "removed from Today") }
        if before.dueAt != after.dueAt { parts.append("due date") }
        if before.project != after.project { parts.append("project: \(after.project ?? "—")") }
        if before.tags != after.tags { parts.append("tags") }
        if before.completedAt != after.completedAt, before.status == after.status { parts.append("completion date") }
        if before.sortKey != after.sortKey && parts.isEmpty { parts.append("order") }
        return parts.joined(separator: ", ")
    }

    // MARK: - Public writes

    @discardableResult
    public func create(_ draft: TaskItem, links: [LinkDraft] = [], actor: String = TaskStore.userActor, trace: String? = nil, atTop: Bool = false) throws -> TaskItem {
        let trace = trace ?? Trace.new()
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw StoreError.invalid("title is empty") }
        guard (0...3).contains(draft.priority) else { throw StoreError.invalid("priority must be 0...3") }
        let t = try write("create") { () throws -> TaskItem in
            var t = draft
            t.title = title
            t.tags = Self.normalizeTags(t.tags)
            t.createdBy = actor
            t.createdAt = now()
            t.updatedAt = t.createdAt
            if actor == Self.userActor, draft.priority != 2 { t.priorityLocked = true }
            t.sortKey = atTop ? FractionalIndex.before(try firstSortKey(priority: t.priority))
                              : FractionalIndex.after(try lastSortKey(priority: t.priority))
            if !t.status.isOpen {
                if let c = draft.completedAt, c > t.createdAt { throw StoreError.invalid("completed_at is in the future") }
                t.completedAt = draft.completedAt ?? t.createdAt
                t.completedBy = actor
            }
            try insertRow(t)
            t.links = []
            for l in links {
                // Already mirrored by another task: this one links it as related.
                let link = TaskLink(taskID: t.id, source: l.source, externalID: l.externalID, url: l.url, externalTitle: l.externalTitle,
                                    externalStatus: l.externalStatus, lastSeenAt: actor == Self.userActor ? nil : now(),
                                    primary: try !primaryExists(l.source, l.externalID))
                try insertLink(link)
                t.links.append(link)
            }
            try record("create", task: t.id, actor: actor, before: nil, after: t, summary: "created", trace: trace)
            return t
        }
        Log.shared.info(.db, "task created", ["id": .string(t.id), "actor": .string(actor), "links": .int(links.count)], trace: trace)
        return t
    }

    @discardableResult
    public func update(id: String, _ patch: TaskPatch, actor: String = TaskStore.userActor, trace: String? = nil) throws -> UpdateResult {
        let trace = trace ?? Trace.new()
        let r = try write("update") { () throws -> UpdateResult in
            let before = try load(id)
            var after = before
            var ignored: [String] = []
            try apply(patch, to: &after, actor: actor, ignored: &ignored)
            // Moving to another priority group puts the task at the end of that group.
            if after.priority != before.priority, patch.sortKey == nil {
                after.sortKey = FractionalIndex.after(try lastSortKey(priority: after.priority))
            }
            guard after != before else { return UpdateResult(task: before, ignored: ignored) }
            after.updatedAt = now()
            try writeRow(after)
            try outboxForStatusChange(before: before, after: after, actor: actor, trace: trace)
            let kind = before.status != after.status ? "status" : "update"
            try record(kind, task: id, actor: actor, before: before, after: after, summary: Self.describe(patch, before: before, after: after), trace: trace)
            return UpdateResult(task: try load(id), ignored: ignored)
        }
        Log.shared.info(.db, "task updated", ["id": .string(id), "actor": .string(actor), "ignored": .string(r.ignored.joined(separator: ","))], trace: trace)
        return r
    }

    /// Several tasks in one undoable step (multi-select actions).
    public func updateMany(ids: [String], _ patch: TaskPatch, actor: String = TaskStore.userActor, trace: String? = nil) throws {
        let trace = trace ?? Trace.new()
        return try write("updateMany") {
            for id in ids { _ = try update(id: id, patch, actor: actor, trace: trace) }
        }
    }

    /// Drag and drop: put `id` into `priority` between two neighbours (by id).
    @discardableResult
    public func move(id: String, priority: Int, after prevID: String?, before nextID: String?, actor: String = TaskStore.userActor, trace: String? = nil) throws -> TaskItem {
        let trace = trace ?? Trace.new()
        return try write("move") { () throws -> TaskItem in
            let prev = try prevID.flatMap { try task(id: $0) }
            let next = try nextID.flatMap { try task(id: $0) }
            let key: String
            if prev == nil && next == nil {
                key = FractionalIndex.after(try lastSortKey(priority: priority))
            } else {
                key = FractionalIndex.between(prev?.sortKey, next?.sortKey)
            }
            return try update(id: id, TaskPatch(priority: priority, sortKey: key), actor: actor, trace: trace).task
        }
    }

    @discardableResult
    public func addLink(taskID: String, _ l: LinkDraft, actor: String = TaskStore.userActor, trace: String? = nil) throws -> TaskItem {
        let trace = trace ?? Trace.new()
        return try write("addLink") { () throws -> TaskItem in
            let before = try load(taskID)
            if let existing = try db.query("SELECT * FROM task_links WHERE source = ? AND external_id = ? AND task_id = ?", l.source.rawValue, l.externalID, taskID).first.map(decodeLink) {
                var e = existing
                e.url = l.url ?? e.url
                e.externalTitle = l.externalTitle ?? e.externalTitle
                e.externalStatus = l.externalStatus ?? e.externalStatus
                try writeLink(e)
            } else {
                try insertLink(TaskLink(taskID: taskID, source: l.source, externalID: l.externalID, url: l.url,
                                        externalTitle: l.externalTitle, externalStatus: l.externalStatus,
                                        lastSeenAt: actor == Self.userActor ? nil : now(),
                                        primary: try !primaryExists(l.source, l.externalID)))
            }
            let after = try load(taskID)
            try record("link", task: taskID, actor: actor, before: before, after: after, summary: "link \(l.source.title) \(l.externalID)", trace: trace)
            return after
        }
    }

    @discardableResult
    public func removeLink(taskID: String, linkID: String? = nil, source: LinkSource? = nil, externalID: String? = nil,
                           actor: String = TaskStore.userActor, trace: String? = nil) throws -> TaskItem {
        let trace = trace ?? Trace.new()
        return try write("removeLink") { () throws -> TaskItem in
            let before = try load(taskID)
            guard let link = before.links.first(where: { l in
                if let linkID { return l.id == linkID }
                return l.source == source && l.externalID == externalID
            }) else { throw StoreError.notFound("link on task \(taskID)") }
            try db.run("DELETE FROM outbox WHERE link_id = ? AND state = 'pending'", link.id)
            try db.run("DELETE FROM task_links WHERE id = ?", link.id)
            let after = try load(taskID)
            try record("unlink", task: taskID, actor: actor, before: before, after: after, summary: "link removed \(link.source.title) \(link.externalID)", trace: trace)
            return after
        }
    }

    /// Idempotent create-or-update keyed by `(source, external_id)`. Without a link it always creates.
    public func upsert(link: LinkDraft?, title: String?, notes: String?, priority: Int?, dueAt: Date??, project: String??, tags: [String]?,
                       status: TaskStatus?, completedAt: Date? = nil, kind: TaskKind? = nil, startAt: Date?? = nil, actor: String, trace: String? = nil) throws -> UpsertResult {
        let trace = trace ?? Trace.new()
        return try write("upsert") { () throws -> UpsertResult in
            if let link, let existing = try task(source: link.source, externalID: link.externalID) {
                let patch = TaskPatch(title: title, notes: notes, status: status, priority: priority, dueAt: dueAt, project: project, tags: tags,
                                      completedAt: completedAt, kind: kind, startAt: startAt)
                let r = try update(id: existing.id, patch, actor: actor, trace: trace)
                // Refresh what the source said about itself.
                if var l = r.task.links.first(where: { $0.source == link.source && $0.externalID == link.externalID }) {
                    l.url = link.url ?? l.url
                    l.externalTitle = link.externalTitle ?? l.externalTitle
                    l.externalStatus = link.externalStatus ?? l.externalStatus
                    l.lastSeenAt = now()
                    try writeLink(l)
                }
                try touchSource(link.source)
                return UpsertResult(task: try load(existing.id), created: false, ignored: r.ignored)
            }
            guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw StoreError.invalid("title is required to create a task")
            }
            let initial = status ?? (actor == Self.userActor ? .todo : .inbox)
            let draft = TaskItem(title: title, notes: notes ?? "", status: initial,
                                 priority: priority ?? 2, dueAt: dueAt ?? nil, project: project ?? nil, tags: tags ?? [],
                                 completedAt: initial.isOpen ? nil : completedAt, kind: kind ?? .bau, startAt: startAt ?? nil)
            let t = try create(draft, links: link.map { [$0] } ?? [], actor: actor, trace: trace)
            if let link { try touchSource(link.source) }
            return UpsertResult(task: t, created: true, ignored: [])
        }
    }

    private func touchSource(_ s: LinkSource) throws {
        try db.run("INSERT INTO sources (source, last_sync_at) VALUES (?, ?) ON CONFLICT(source) DO UPDATE SET last_sync_at = excluded.last_sync_at",
                   s.rawValue, now())
    }

    /// The agent reports every open item of a source. Links not in the list are
    /// marked closed in the source; their open tasks are returned so the UI can
    /// show them (the task itself is not auto-closed — the user decides).
    /// `prefix` limits the report to links whose external id starts with it (one MCP
    /// server among many sharing source `other`, e.g. "mcp:nebius:").
    public func syncReport(source: LinkSource, prefix: String? = nil, openExternalIDs: [String], actor: String, trace: String? = nil) throws -> [TaskItem] {
        let trace = trace ?? Trace.new()
        return try write("syncReport") { () throws -> [TaskItem] in
            let open = Set(openExternalIDs)
            let links = try db.query("SELECT * FROM task_links WHERE source = ? AND is_primary = 1", source.rawValue).map(decodeLink)
                .filter { prefix == nil || $0.externalID.hasPrefix(prefix!) }
            var affected: [String] = []
            let t = now()
            for var l in links {
                if open.contains(l.externalID) {
                    l.lastSeenAt = t
                    if l.closedInSourceAt != nil { l.closedInSourceAt = nil }
                    try writeLink(l)
                } else if l.closedInSourceAt == nil {
                    let before = try load(l.taskID)
                    l.closedInSourceAt = t
                    l.externalStatus = l.externalStatus ?? "closed"
                    try writeLink(l)
                    try db.run("DELETE FROM outbox WHERE link_id = ? AND action = 'close' AND state = 'pending'", l.id)
                    let after = try load(l.taskID)
                    try record("source_closed", task: l.taskID, actor: actor, before: before, after: after,
                               summary: "closed in \(source.title): \(l.externalID)", trace: trace)
                    affected.append(l.taskID)
                }
            }
            try touchSource(source)
            return try affected.compactMap { try task(id: $0) }.filter(\.isOpen)
        }
    }

    // MARK: - Outbox

    public func outbox(states: Set<OutboxState>? = nil, includeDeferred: Bool = true) throws -> [OutboxItem] {
        try locked {
            var items = try db.query("SELECT * FROM outbox ORDER BY created_at, id").map(decodeOutbox)
            if let states { items = items.filter { states.contains($0.state) } }
            if !includeDeferred {
                let t = now()
                items = items.filter { $0.state != .pending || $0.notBefore <= t }
            }
            return items
        }
    }

    public func outbox(taskID: String) throws -> [OutboxItem] {
        try locked { try db.query("SELECT * FROM outbox WHERE task_id = ? ORDER BY created_at", taskID).map(decodeOutbox) }
    }

    /// When the earliest deferred pending row becomes visible to agents, if any.
    public func nextOutboxReadyAt() throws -> Date? {
        try locked { try db.query("SELECT MIN(not_before) AS t FROM outbox WHERE state = 'pending'").first?["t"].date }
    }

    /// Makes deferred rows visible now (e.g. "sync now" or app quitting).
    public func releaseDeferredOutbox() throws {
        _ = try write("releaseOutbox") { try db.run("UPDATE outbox SET not_before = ? WHERE state = 'pending' AND not_before > ?", now(), now()) }
    }

    /// Atomically moves ready pending rows (all, or the given ids) to `claimed`.
    public func claimOutbox(ids: [String]? = nil, by agent: String, trace: String? = nil) throws -> [OutboxItem] {
        try write("claimOutbox") { () throws -> [OutboxItem] in
            let t = now()
            let ready = try db.query("SELECT * FROM outbox WHERE state = 'pending' AND not_before <= ? ORDER BY created_at", t).map(decodeOutbox)
            let chosen = ids.map { want in ready.filter { want.contains($0.id) } } ?? ready
            for o in chosen {
                try db.run("UPDATE outbox SET state = 'claimed', claimed_by = ?, updated_at = ? WHERE id = ? AND state = 'pending'", agent, t, o.id)
                Log.shared.info(.outbox, "claimed", ["id": .string(o.id), "by": .string(agent)], trace: trace ?? o.traceID)
            }
            return try chosen.compactMap { o in try db.query("SELECT * FROM outbox WHERE id = ?", o.id).first.map(decodeOutbox) }
        }
    }

    @discardableResult
    public func ackOutbox(id: String, success: Bool, error: String? = nil, by agent: String, trace: String? = nil) throws -> OutboxItem {
        try write("ackOutbox") { () throws -> OutboxItem in
            guard let o = try db.query("SELECT * FROM outbox WHERE id = ?", id).first.map(decodeOutbox) else {
                throw StoreError.notFound("outbox \(id)")
            }
            guard o.state == .claimed || o.state == .pending || o.state == .failed else {
                throw StoreError.conflict("outbox \(id) is \(o.state.rawValue)")
            }
            let state: OutboxState = success ? .done : .failed
            try db.run("UPDATE outbox SET state = ?, error = ?, claimed_by = COALESCE(claimed_by, ?), updated_at = ? WHERE id = ?",
                       state.rawValue, success ? nil : (error ?? "unknown error"), agent, now(), id)
            if let l = try db.query("SELECT * FROM task_links WHERE id = ?", o.linkID).first.map(decodeLink) {
                var l = l
                if success {
                    switch o.action {
                    case .close: l.closedInSourceAt = now(); l.externalStatus = "closed"
                    case .reopen: l.closedInSourceAt = nil; l.externalStatus = "open"
                    case .comment: break
                    }
                    try writeLink(l)
                }
                let before = try load(o.taskID)
                try record(success ? "outbox_done" : "outbox_failed", task: o.taskID, actor: agent, before: before, after: before,
                           summary: success ? "\(o.action == .close ? "closed" : o.action == .reopen ? "reopened" : "comment") in \(l.source.title)"
                                            : "failed in \(l.source.title): \(error ?? "")",
                           trace: trace ?? o.traceID)
            }
            Log.shared.log(success ? .info : .warn, .outbox, success ? "done" : "failed",
                           ["id": .string(id), "by": .string(agent), "error": .of(error)], trace: trace ?? o.traceID)
            return try db.query("SELECT * FROM outbox WHERE id = ?", id).first.map(decodeOutbox)!
        }
    }

    /// Puts a failed row back in the queue.
    public func retryOutbox(id: String) throws {
        _ = try write("retryOutbox") {
            try db.run("UPDATE outbox SET state = 'pending', error = NULL, claimed_by = NULL, not_before = ?, updated_at = ? WHERE id = ? AND state IN ('failed','claimed')",
                       now(), now(), id)
        }
        Log.shared.info(.outbox, "retry", ["id": .string(id)])
    }

    /// Claimed rows older than `olderThan` go back to pending (agent died mid-run).
    public func requeueStaleClaims(olderThan: TimeInterval) throws {
        let n = try write("requeue") {
            try db.run("UPDATE outbox SET state = 'pending', claimed_by = NULL, updated_at = ? WHERE state = 'claimed' AND updated_at < ?",
                       now(), now().addingTimeInterval(-olderThan))
        }
        if n > 0 { Log.shared.warn(.outbox, "requeued stale claims", ["count": .int(n)]) }
    }

    // MARK: - Undo

    /// Whether `undoLast` has anything to revert.
    public func canUndo(actor: String = TaskStore.userActor) -> Bool {
        (try? locked { try db.query("SELECT 1 FROM events WHERE actor = ? AND undone = 0 AND kind NOT IN ('undo') AND trace_id IS NOT NULL LIMIT 1", actor) })?.isEmpty == false
    }

    /// Reverts the latest action (all events sharing its trace id) made by `actor`.
    /// Returns the trace id that was undone.
    @discardableResult
    public func undoLast(actor: String = TaskStore.userActor) throws -> String? {
        let trace: String? = try write("undo") { () throws -> String? in
            guard let trace = try db.query("""
                SELECT trace_id FROM events WHERE actor = ? AND undone = 0 AND kind != 'undo' AND trace_id IS NOT NULL ORDER BY id DESC LIMIT 1
                """, actor).first?["trace_id"].string else { return nil }
            let rows = try db.query("SELECT * FROM events WHERE trace_id = ? AND undone = 0 ORDER BY id DESC", trace)
            for r in rows {
                guard let tid = r["task_id"].string else { continue }
                let before = r["before_json"].string.flatMap { try? decoder.decode(TaskItem.self, from: Data($0.utf8)) }
                let current = try task(id: tid)
                if let before {
                    try restore(before, current: current, trace: trace)
                } else if current != nil {
                    // Undo of a creation.
                    try db.run("DELETE FROM tasks WHERE id = ?", tid)
                }
                try db.run("UPDATE events SET undone = 1 WHERE id = ?", r["id"].int ?? 0)
            }
            // Drop source actions from this trace that nobody has picked up yet.
            try db.run("DELETE FROM outbox WHERE trace_id = ? AND state = 'pending'", trace)
            try db.run("INSERT INTO events (task_id, actor, kind, summary, trace_id, created_at) VALUES (NULL, ?, 'undo', 'undo', ?, ?)",
                       actor, Trace.new(), now())
            return trace
        }
        if let trace { Log.shared.info(.ui, "undo", ["undone_trace": .string(trace)], trace: trace) }
        return trace
    }

    private func restore(_ snap: TaskItem, current: TaskItem?, trace: String) throws {
        var t = snap
        t.updatedAt = now()
        if current == nil {
            try insertRow(t)
        } else {
            try writeRow(t)
        }
        let currentLinks = current?.links ?? []
        for l in currentLinks where !snap.links.contains(where: { $0.id == l.id }) {
            try db.run("DELETE FROM task_links WHERE id = ?", l.id)
        }
        for l in snap.links {
            if currentLinks.contains(where: { $0.id == l.id }) {
                // Keep source-side facts that arrived since (closed_in_source etc).
                continue
            }
            if try db.query("SELECT 1 FROM task_links WHERE id = ?", l.id).isEmpty {
                var l = l
                if l.primary, try primaryExists(l.source, l.externalID) { l.primary = false }
                try insertLink(l)
            }
        }
        // A close that already ran in the source must be reversed there.
        if let current, !current.status.isOpen, snap.status.isOpen {
            let restored = try load(snap.id)
            for link in restored.links {
                let ran = try db.query("SELECT 1 FROM outbox WHERE link_id = ? AND action = 'close' AND state IN ('claimed','done') AND trace_id = ? LIMIT 1", link.id, trace)
                if !ran.isEmpty { try enqueue(.reopen, task: restored, link: link, trace: Trace.new()) }
            }
        }
    }

    // MARK: - Agent runs

    public func saveRun(_ r: AgentRunRecord) throws {
        _ = try write("saveRun") {
            try db.run("""
                INSERT INTO agent_runs (id, profile, trigger, prompt, command, status, created_at, started_at, finished_at, exit_code, log_tail, trace_id, error)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET status=excluded.status, started_at=excluded.started_at, finished_at=excluded.finished_at,
                  exit_code=excluded.exit_code, log_tail=excluded.log_tail, error=excluded.error, command=excluded.command
                """, [r.id, r.profile, r.trigger, r.prompt, r.command, r.status.rawValue, r.createdAt, r.startedAt, r.finishedAt,
                      r.exitCode, r.logTail, r.traceID, r.error])
        }
    }

    public func runs(limit: Int = 50) throws -> [AgentRunRecord] {
        try locked {
            try db.query("SELECT * FROM agent_runs ORDER BY created_at DESC LIMIT ?", limit).map { r in
                AgentRunRecord(id: r["id"].string ?? "", profile: r["profile"].string ?? "", trigger: r["trigger"].string ?? "",
                               prompt: r["prompt"].string ?? "", command: r["command"].string ?? "",
                               status: AgentRunStatus(rawValue: r["status"].string ?? "") ?? .failed,
                               createdAt: r["created_at"].date ?? Date(), startedAt: r["started_at"].date, finishedAt: r["finished_at"].date,
                               exitCode: r["exit_code"].int, logTail: r["log_tail"].string ?? "", traceID: r["trace_id"].string,
                               error: r["error"].string)
            }
        }
    }

    /// Runs left "running" by a crash are marked failed at startup.
    public func failInterruptedRuns() throws {
        _ = try write("failInterrupted") {
            try db.run("UPDATE agent_runs SET status = 'failed', error = 'interrupted', finished_at = ? WHERE status IN ('running','waiting_permission','queued')", now())
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension Log {
    public func log(_ l: LogLevel, _ c: LogCategory, _ msg: String, _ fields: [String: LogValue] = [:], trace: String? = nil) {
        write(l, c, msg, fields, trace)
    }
}

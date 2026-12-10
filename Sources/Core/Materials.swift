import Foundation

/// Pasted text (a meeting transcript, notes, a thread) kept as is. An agent run
/// turns it into minutes and proposed action items; the user picks which items
/// become tasks.
public enum MaterialStatus: String, Codable, CaseIterable, Sendable {
    case new, processing, done, failed

    public var title: String {
        switch self {
        case .new: "не обработан"
        case .processing: "обрабатывается"
        case .done: "обработан"
        case .failed: "ошибка"
        }
    }
}

public struct MaterialItem: Codable, Equatable, Identifiable, Sendable, Hashable {
    public var id: String
    public var materialID: String
    public var index: Int
    public var text: String
    public var owner: String?
    public var dueAt: Date?
    /// The agent thinks this is the user's own item.
    public var mine: Bool
    public var taskID: String?
    public var dismissed: Bool
}

public struct SourceMaterial: Codable, Equatable, Identifiable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var body: String
    /// The user's note to the agent: "встреча с …, сфокусируйся на …".
    public var hint: String
    public var status: MaterialStatus
    public var minutes: String
    public var error: String?
    public var runID: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var processedAt: Date?
    public var items: [MaterialItem]

    /// Link id on tasks created from item `index`.
    public static func externalID(material: String, index: Int) -> String { "material:\(material)#\(index)" }
    public static func url(_ id: String) -> String { "totododo://material/\(id)" }
}

public struct ProposedItem: Sendable, Equatable {
    public var text: String
    public var owner: String?
    public var dueAt: Date?
    public var mine: Bool

    public init(text: String, owner: String? = nil, dueAt: Date? = nil, mine: Bool = false) {
        self.text = text
        self.owner = owner
        self.dueAt = dueAt
        self.mine = mine
    }
}

extension TaskStore {
    static let schemaV2 = """
    CREATE TABLE materials (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      body TEXT NOT NULL,
      hint TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL,
      minutes TEXT NOT NULL DEFAULT '',
      error TEXT,
      run_id TEXT,
      created_at REAL NOT NULL,
      updated_at REAL NOT NULL,
      processed_at REAL
    );
    CREATE TABLE material_items (
      id TEXT PRIMARY KEY,
      material_id TEXT NOT NULL REFERENCES materials(id) ON DELETE CASCADE,
      idx INTEGER NOT NULL,
      text TEXT NOT NULL,
      owner TEXT,
      due_at REAL,
      mine INTEGER NOT NULL DEFAULT 0,
      task_id TEXT,
      dismissed INTEGER NOT NULL DEFAULT 0,
      UNIQUE(material_id, idx)
    );
    CREATE INDEX material_items_material ON material_items(material_id);
    """

    private func decodeItem(_ r: Row) -> MaterialItem {
        MaterialItem(id: r["id"].string ?? "", materialID: r["material_id"].string ?? "", index: r["idx"].int ?? 0,
                     text: r["text"].string ?? "", owner: r["owner"].string, dueAt: r["due_at"].date, mine: r["mine"].bool,
                     taskID: r["task_id"].string, dismissed: r["dismissed"].bool)
    }

    private func decodeMaterial(_ r: Row, items: [MaterialItem]) -> SourceMaterial {
        SourceMaterial(id: r["id"].string ?? "", title: r["title"].string ?? "", body: r["body"].string ?? "", hint: r["hint"].string ?? "",
                 status: MaterialStatus(rawValue: r["status"].string ?? "") ?? .new, minutes: r["minutes"].string ?? "",
                 error: r["error"].string, runID: r["run_id"].string, createdAt: r["created_at"].date ?? Date(),
                 updatedAt: r["updated_at"].date ?? Date(), processedAt: r["processed_at"].date, items: items)
    }

    public func materials() throws -> [SourceMaterial] {
        try locked {
            var items: [String: [MaterialItem]] = [:]
            for i in try db.query("SELECT * FROM material_items ORDER BY idx").map(decodeItem) {
                items[i.materialID, default: []].append(i)
            }
            return try db.query("SELECT * FROM materials ORDER BY created_at DESC").map { decodeMaterial($0, items: items[$0["id"].string ?? ""] ?? []) }
        }
    }

    public func material(id: String) throws -> SourceMaterial? {
        try locked {
            guard let r = try db.query("SELECT * FROM materials WHERE id = ?", id).first else { return nil }
            let items = try db.query("SELECT * FROM material_items WHERE material_id = ? ORDER BY idx", id).map(decodeItem)
            return decodeMaterial(r, items: items)
        }
    }

    private func loadMaterial(_ id: String) throws -> SourceMaterial {
        guard let m = try material(id: id) else { throw StoreError.notFound("material \(id)") }
        return m
    }

    static func defaultTitle(for body: String, now: Date) -> String {
        let first = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        if first.isEmpty { return "Материал \(now.formatted(date: .abbreviated, time: .shortened))" }
        return first.count > 80 ? String(first.prefix(80)) + "…" : first
    }

    @discardableResult
    public func createMaterial(title: String? = nil, body: String, hint: String = "") throws -> SourceMaterial {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw StoreError.invalid("text is empty") }
        let id = ULID.make()
        let t = now()
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? Self.defaultTitle(for: text, now: t)
        try write("createMaterial") {
            try db.run("INSERT INTO materials (id, title, body, hint, status, created_at, updated_at) VALUES (?,?,?,?,?,?,?)",
                       id, name, text, hint, MaterialStatus.new.rawValue, t, t)
        }
        Log.shared.info(.db, "material created", ["id": .string(id), "chars": .int(text.count)])
        return try loadMaterial(id)
    }

    @discardableResult
    public func updateMaterial(id: String, title: String? = nil, hint: String? = nil) throws -> SourceMaterial {
        try write("updateMaterial") {
            let m = try loadMaterial(id)
            try db.run("UPDATE materials SET title = ?, hint = ?, updated_at = ? WHERE id = ?",
                       title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? m.title, hint ?? m.hint, now(), id)
        }
        return try loadMaterial(id)
    }

    public func setMaterialStatus(id: String, _ s: MaterialStatus, runID: String? = nil, error: String? = nil) throws {
        try write("materialStatus") {
            try db.run("UPDATE materials SET status = ?, run_id = COALESCE(?, run_id), error = ?, updated_at = ? WHERE id = ?",
                       s.rawValue, runID, error, now(), id)
        }
        Log.shared.info(.db, "material status", ["id": .string(id), "status": .string(s.rawValue), "error": .of(error)])
    }

    public func deleteMaterial(id: String) throws {
        try write("deleteMaterial") { try db.run("DELETE FROM materials WHERE id = ?", id) }
        Log.shared.info(.db, "material deleted", ["id": .string(id)])
    }

    /// The agent's result. Proposed items replace earlier proposals that were not
    /// turned into tasks; items that already have tasks stay.
    @discardableResult
    public func saveMinutes(id: String, minutes: String, title: String?, items: [ProposedItem], actor: String, trace: String? = nil) throws -> SourceMaterial {
        let text = minutes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw StoreError.invalid("minutes are empty") }
        try write("saveMinutes") {
            _ = try loadMaterial(id)
            try db.run("DELETE FROM material_items WHERE material_id = ? AND task_id IS NULL", id)
            var next = (try db.query("SELECT MAX(idx) AS m FROM material_items WHERE material_id = ?", id).first?["m"].int ?? 0) + 1
            for p in items {
                let t = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                try db.run("INSERT INTO material_items (id, material_id, idx, text, owner, due_at, mine) VALUES (?,?,?,?,?,?,?)",
                           ULID.make(), id, next, t, p.owner?.nilIfEmpty, p.dueAt, p.mine)
                next += 1
            }
            var sql = "UPDATE materials SET minutes = ?, status = 'done', error = NULL, processed_at = ?, updated_at = ?"
            var args: [SQLConvertible] = [text, now(), now()]
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                sql += ", title = ?"
                args.append(title)
            }
            sql += " WHERE id = ?"
            args.append(id)
            try db.run(sql, args)
        }
        Log.shared.info(.db, "minutes saved", ["id": .string(id), "items": .int(items.count), "actor": .string(actor)], trace: trace)
        return try loadMaterial(id)
    }

    public func dismissMaterialItem(id: String, _ dismissed: Bool = true) throws {
        try write("dismissItem") { try db.run("UPDATE material_items SET dismissed = ? WHERE id = ?", dismissed, id) }
    }

    /// Turns proposed items into tasks (one undoable step), linked back to the material.
    @discardableResult
    public func createTasks(fromItems ids: [String], trace: String? = nil) throws -> [TaskItem] {
        let trace = trace ?? Trace.new()
        return try write("tasksFromItems") { () throws -> [TaskItem] in
            var out: [TaskItem] = []
            for itemID in ids {
                guard let row = try db.query("SELECT * FROM material_items WHERE id = ?", itemID).first else { continue }
                let item = decodeItem(row)
                // A task removed by undo frees the item again.
                if let tid = item.taskID, try task(id: tid) != nil { continue }
                let m = try loadMaterial(item.materialID)
                var notes = "Из материала «\(m.title)»"
                if let o = item.owner, !item.mine { notes += "\nИсполнитель: \(o)" }
                notes += "\n\n\(item.text)"
                let draft = TaskItem(title: Self.taskTitle(item.text), notes: notes, status: item.mine || item.owner == nil ? .todo : .waiting,
                                     dueAt: item.dueAt)
                let link = LinkDraft(source: .other, externalID: SourceMaterial.externalID(material: m.id, index: item.index),
                                     url: SourceMaterial.url(m.id), externalTitle: m.title)
                let t = try create(draft, links: [link], trace: trace)
                try db.run("UPDATE material_items SET task_id = ?, dismissed = 0 WHERE id = ?", t.id, itemID)
                out.append(t)
            }
            return out
        }
    }

    static func taskTitle(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return first.count > 140 ? String(first.prefix(140)) + "…" : first
    }
}

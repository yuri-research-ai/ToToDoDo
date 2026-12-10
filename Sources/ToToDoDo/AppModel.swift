import AgentRunner
import AppKit
import Core
import SwiftUI

enum SidebarItem: Hashable {
    case inbox, today, upcoming, waiting, all, done, materials
    case kind(TaskKind)
    case source(LinkSource)
    case server(String)
    case project(String)

    var title: String {
        switch self {
        case .kind(let k): k.title
        case .inbox: "Inbox"
        case .today: "Today"
        case .upcoming: "Upcoming"
        case .waiting: "Waiting"
        case .all: "All"
        case .done: "Done"
        case .materials: "Materials"
        case .source(let s): s.title
        case .server(let n): n
        case .project(let p): p
        }
    }

    var icon: String {
        switch self {
        case .inbox: "tray"
        case .today: "star"
        case .upcoming: "calendar"
        case .waiting: "hourglass"
        case .all: "list.bullet"
        case .done: "checkmark.circle"
        case .materials: "doc.text"
        case .kind(let k): k.icon
        case .source: "link"
        case .server: "server.rack"
        case .project: "folder"
        }
    }
}

enum ListMode: String, CaseIterable {
    case list, board, calendar
    var title: String {
        switch self {
        case .list: "List"
        case .board: "Board"
        case .calendar: "Calendar"
        }
    }
    var icon: String {
        switch self {
        case .list: "list.bullet"
        case .board: "rectangle.split.3x1"
        case .calendar: "calendar"
        }
    }
}

/// UI state over the store. Every mutation goes through here so it is logged
/// with a trace id and can be undone.
@MainActor
final class AppModel: ObservableObject {
    let store: TaskStore

    @Published private(set) var tasks: [TaskItem] = []
    @Published private(set) var syncTimes: [LinkSource: Date] = [:]
    @Published private(set) var outboxByTask: [String: [OutboxItem]] = [:]
    @Published private(set) var materials: [SourceMaterial] = []
    @Published var selectedMaterial: String?
    /// Set by the app: start the agent on a material.
    var onProcessMaterial: ((SourceMaterial) -> Void)?
    @Published var sidebar: SidebarItem = .today
    @Published var selection: Set<String> = []
    @Published var search = ""
    @Published var mode: ListMode = .list
    @Published var showInspector = true
    @Published var showPalette = false
    /// Tasks waiting for a prompt in the Delegate to Agent sheet.
    @Published var delegateIDs: [String] = []
    @Published var lastError: String?
    /// Ids of tasks that just completed, for the completion animation.
    @Published var justCompleted: Set<String> = []

    /// Soft limit for "Today"; exceeding it only shows a hint.
    let todayLimit = 7

    /// Called after a UI action enqueued outbox rows (AgentRunner hooks in here).
    var onOutboxChanged: (() -> Void)?

    private var reloadScheduled = false

    init(store: TaskStore) {
        self.store = store
        store.observe { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        reload()
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.reloadScheduled = false
            self?.reload()
        }
    }

    func reload() {
        do {
            let all = try store.tasks()
            if all != tasks { tasks = all }
            syncTimes = try store.sourceSyncTimes()
            var ob: [String: [OutboxItem]] = [:]
            for o in try store.outbox() { ob[o.taskID, default: []].append(o) }
            outboxByTask = ob
            let mats = try store.materials()
            if mats != materials { materials = mats }
            selection = selection.filter { id in all.contains { $0.id == id } }
        } catch {
            report(error, "reload")
        }
    }

    // MARK: - Derived

    var projects: [String] {
        Array(Set(tasks.filter(\.isOpen).compactMap(\.project))).sorted { $0.localizedCompare($1) == .orderedAscending }
    }

    var sources: [LinkSource] {
        let used = Set(tasks.flatMap { $0.links.map(\.source) })
        return LinkSource.allCases.filter { used.contains($0) || syncTimes[$0] != nil }
    }

    func items(for item: SidebarItem) -> [TaskItem] {
        let now = Date()
        let cal = Calendar.current
        let base: [TaskItem]
        switch item {
        case .inbox: base = tasks.filter { $0.status == .inbox }
        case .today: base = tasks.filter { $0.isInToday(now: now) }
        case .upcoming:
            let end = cal.startOfDay(for: now).addingTimeInterval(86400)
            base = tasks.filter { $0.isOpen && (($0.dueAt.map { $0 >= end } ?? false) || ($0.startAt.map { $0 >= end } ?? false)) }
        case .waiting: base = tasks.filter { $0.status == .waiting }
        case .all: base = tasks.filter(\.isOpen)
        case .done: base = tasks.filter { !$0.isOpen }.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
        case .source(let s): base = tasks.filter { $0.isOpen && $0.links.contains { $0.source == s } }
        case .project(let p): base = tasks.filter { $0.isOpen && $0.project == p }
        case .kind(let k): base = tasks.filter { $0.isOpen && $0.kind == k }
        case .materials: base = []
        case .server(let n): base = tasks.filter { $0.isOpen && $0.links.contains { ServerRecipe.owns(server: n, link: $0) } }
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        let filtered = q.isEmpty ? base : base.filter { t in
            ([t.title, t.notes, t.project ?? ""] + t.tags + t.links.map(\.externalID)).contains { $0.localizedCaseInsensitiveContains(q) }
        }
        if case .done = item { return filtered }
        if case .upcoming = item {
            func next(_ t: TaskItem) -> Date { [t.startAt, t.dueAt].compactMap { $0 }.filter { $0 >= cal.startOfDay(for: now) }.min() ?? .distantFuture }
            return filtered.sorted { (next($0), $0.priority) < (next($1), $1.priority) }
        }
        return filtered // already in default order from the store
    }

    func count(_ item: SidebarItem) -> Int {
        if item == .materials { return materials.filter { $0.status == .new || $0.status == .failed }.count }
        return items(for: item).count
    }

    var visible: [TaskItem] { items(for: sidebar) }

    func groups() -> [(priority: Int, tasks: [TaskItem])] {
        let v = visible
        return (0...3).map { p in (p, v.filter { $0.priority == p }) }
    }

    func task(_ id: String) -> TaskItem? { tasks.first { $0.id == id } }

    var selectedTask: TaskItem? {
        selection.count == 1 ? selection.first.flatMap(task) : nil
    }

    // MARK: - Mutations

    private func report(_ error: Error, _ op: String) {
        lastError = "\(error)"
        Log.shared.error(.ui, "action failed", ["op": .string(op), "error": .string("\(error)")])
    }

    private func perform(_ op: String, _ fields: [String: LogValue] = [:], _ body: (String) throws -> Void) {
        let trace = Trace.new()
        let pendingBefore = store.outboxPendingCount()
        Log.shared.info(.ui, op, fields, trace: trace)
        do {
            try body(trace)
            lastError = nil
        } catch {
            report(error, op)
        }
        reload()
        if store.outboxPendingCount() != pendingBefore { onOutboxChanged?() }
    }

    @discardableResult
    func add(text: String, defaults: TaskItem? = nil) -> TaskItem? {
        let e = QuickEntry.parse(text)
        guard !e.title.isEmpty else { return nil }
        var draft = defaults ?? TaskItem(title: e.title)
        draft.title = e.title
        if let p = e.priority { draft.priority = p }
        draft.tags += e.tags
        if e.today { draft.today = true }
        if let d = e.dueAt { draft.dueAt = d }
        // New tasks land where the user is looking.
        switch sidebar {
        case .today: draft.today = true
        case .waiting: draft.status = .waiting
        case .inbox: draft.status = .inbox
        case .project(let p): draft.project = draft.project ?? p
        case .kind(let k): draft.kind = k
        default: break
        }
        var created: TaskItem?
        perform("create", ["links": .int(e.links.count)]) { trace in
            created = try store.create(draft, links: e.links, trace: trace)
        }
        if let created { selection = [created.id] }
        return created
    }

    func update(_ id: String, _ patch: TaskPatch, op: String = "edit") {
        perform(op, ["task": .string(id)]) { trace in try store.update(id: id, patch, trace: trace) }
    }

    func updateSelected(_ patch: TaskPatch, op: String) {
        let ids = Array(selection)
        guard !ids.isEmpty else { return }
        perform(op, ["count": .int(ids.count)]) { trace in try store.updateMany(ids: ids, patch, trace: trace) }
    }

    func toggleDone(_ id: String) {
        guard let t = task(id) else { return }
        let done = t.isOpen
        if done {
            justCompleted.insert(id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.justCompleted.remove(id) }
        }
        update(id, TaskPatch(status: done ? .done : .todo), op: done ? "complete" : "reopen")
    }

    func toggleDoneSelected() {
        let sel = selection.compactMap(task)
        guard !sel.isEmpty else { return }
        let allDone = sel.allSatisfy { !$0.isOpen }
        updateSelected(TaskPatch(status: allDone ? .todo : .done), op: allDone ? "reopen" : "complete")
    }

    func setPriority(_ p: Int, ids: [String]? = nil) {
        let ids = ids ?? Array(selection)
        perform("priority", ["priority": .int(p), "count": .int(ids.count)]) { trace in
            try store.updateMany(ids: ids, TaskPatch(priority: p), trace: trace)
        }
    }

    func toggleTodaySelected() {
        let sel = selection.compactMap(task)
        guard !sel.isEmpty else { return }
        let on = !sel.allSatisfy(\.today)
        updateSelected(TaskPatch(today: on), op: on ? "today_on" : "today_off")
    }

    func setToday(_ on: Bool, ids: [String]) {
        perform(on ? "today_on" : "today_off", ["count": .int(ids.count)]) { trace in
            try store.updateMany(ids: ids, TaskPatch(today: on), trace: trace)
        }
    }

    /// Calendar drops: set the due or the start day.
    func setDates(ids: [String], due: Date? = nil, start: Date? = nil) {
        let patch = TaskPatch(dueAt: due.map { .some($0) }, startAt: start.map { .some($0) })
        perform(start != nil ? "start" : "due", ["count": .int(ids.count)]) { trace in
            try store.updateMany(ids: ids, patch, trace: trace)
        }
    }

    func setKind(_ k: TaskKind, ids: [String]) {
        perform("kind", ["count": .int(ids.count), "kind": .string(k.rawValue)]) { trace in
            try store.updateMany(ids: ids, TaskPatch(kind: k), trace: trace)
        }
    }

    func setProject(_ p: String?, ids: [String]) {
        perform("project", ["count": .int(ids.count)]) { trace in
            try store.updateMany(ids: ids, TaskPatch(project: .some(p)), trace: trace)
        }
    }

    func setStatus(_ s: TaskStatus, ids: [String]) {
        perform("status", ["status": .string(s.rawValue), "count": .int(ids.count)]) { trace in
            try store.updateMany(ids: ids, TaskPatch(status: s), trace: trace)
        }
    }

    /// Drop `ids` before `target` (or at the end of `priority` when target is nil).
    func move(_ ids: [String], toPriority priority: Int, before target: String?) {
        let group = visible.filter { $0.priority == priority && !ids.contains($0.id) }
        var prev: String?
        var next: String?
        if let target, let i = group.firstIndex(where: { $0.id == target }) {
            next = group[i].id
            prev = i > 0 ? group[i - 1].id : nil
        } else {
            prev = group.last?.id
        }
        perform("move", ["count": .int(ids.count), "priority": .int(priority)]) { trace in
            // Keep the dragged items in their current relative order.
            let ordered = visible.filter { ids.contains($0.id) }.map(\.id) + ids.filter { id in !visible.contains { $0.id == id } }
            var after = prev
            for id in ordered {
                let t = try store.move(id: id, priority: priority, after: after, before: next, trace: trace)
                after = t.id
            }
        }
    }

    func addLink(_ url: URL, to id: String) {
        let l = LinkExtractor.link(from: url)
        perform("link", ["task": .string(id), "source": .string(l.source.rawValue)]) { trace in
            try store.addLink(taskID: id, l, trace: trace)
        }
    }

    func removeLink(_ link: TaskLink) {
        perform("unlink", ["task": .string(link.taskID)]) { trace in
            try store.removeLink(taskID: link.taskID, linkID: link.id, trace: trace)
        }
    }

    func retryOutbox(_ o: OutboxItem) {
        perform("outbox_retry", ["id": .string(o.id)]) { _ in try store.retryOutbox(id: o.id) }
    }

    func undo() {
        do {
            if let trace = try store.undoLast() {
                Log.shared.info(.ui, "undo", trace: trace)
            }
        } catch {
            report(error, "undo")
        }
        reload()
    }

    var canUndo: Bool { store.canUndo() }
}

extension TaskStore {
    func outboxPendingCount() -> Int {
        (try? outbox(states: [.pending]).count) ?? 0
    }
}

// MARK: - Materials

extension AppModel {
    @discardableResult
    func addMaterial(title: String?, body: String, hint: String) -> SourceMaterial? {
        do {
            let m = try store.createMaterial(title: title, body: body, hint: hint)
            Log.shared.info(.ui, "material_add", ["chars": .int(body.count)])
            reload()
            sidebar = .materials
            selectedMaterial = m.id
            return m
        } catch {
            lastError = "\(error)"
            return nil
        }
    }

    func material(_ id: String?) -> SourceMaterial? { id.flatMap { i in materials.first { $0.id == i } } }

    func processMaterial(_ m: SourceMaterial, hint: String) {
        if hint != m.hint { _ = try? store.updateMaterial(id: m.id, hint: hint) }
        Log.shared.info(.ui, "material_process", ["id": .string(m.id)])
        onProcessMaterial?(material(m.id) ?? m)
        reload()
    }

    func renameMaterial(_ id: String, _ title: String) {
        _ = try? store.updateMaterial(id: id, title: title)
        reload()
    }

    func deleteMaterial(_ id: String) {
        do { try store.deleteMaterial(id: id) } catch { lastError = "\(error)" }
        if selectedMaterial == id { selectedMaterial = nil }
        reload()
    }

    func createTasks(fromItems ids: [String]) {
        do {
            let ts = try store.createTasks(fromItems: ids)
            Log.shared.info(.ui, "material_tasks", ["count": .int(ts.count)])
        } catch {
            lastError = "\(error)"
        }
        reload()
    }

    func dismissItem(_ id: String, _ on: Bool) {
        try? store.dismissMaterialItem(id: id, on)
        reload()
    }

    /// totododo://material/<id>
    func open(url: URL) -> Bool {
        guard url.scheme == "totododo" else { return false }
        if url.host == "material", let id = url.pathComponents.dropFirst().first {
            sidebar = .materials
            selectedMaterial = id
            return true
        }
        return false
    }
}

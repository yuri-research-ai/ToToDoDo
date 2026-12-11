import AppKit
import Core
import SwiftUI

/// Drag payload for tasks dragged inside the app.
enum TaskDrag {
    static let prefix = "totododo-tasks:"
    static func payload(_ ids: [String]) -> String { prefix + ids.joined(separator: ",") }
    static func ids(_ s: String) -> [String]? {
        guard s.hasPrefix(prefix) else { return nil }
        return s.dropFirst(prefix.count).split(separator: ",").map(String.init)
    }
}

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            Group {
                if model.sidebar == .materials {
                    MaterialsView()
                } else {
                    switch model.mode {
                    case .list: TaskListView()
                    case .board: BoardView()
                    case .calendar: CalendarView()
                    }
                }
            }
            // Banners belong to the content column: on the split view they would
            // overlap the sidebar, which does not move down for a safe-area inset.
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    UpdateBanner()
                    if let e = model.lastError {
                        Banner(icon: "exclamationmark.triangle", text: e, tint: .orange) { model.lastError = nil }
                    }
                }
            }
            .inspector(isPresented: Binding(get: { model.showInspector && model.sidebar != .materials }, set: { model.showInspector = $0 })) {
                InspectorView()
                    .inspectorColumnWidth(min: 280, ideal: 340, max: 480)
            }
        }
        .searchable(text: $model.search, placement: .toolbar, prompt: "Search")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                SyncMenu()
                AgentStatusButton()
            }
            ToolbarItemGroup {
                Picker("View", selection: $model.mode) {
                    ForEach(ListMode.allCases, id: \.self) { m in
                        Image(systemName: m.icon).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .help("List / Board")
                Button { model.showInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                    .help("Details panel")
            }
        }
        .navigationTitle(model.sidebar.title)
        .sheet(isPresented: $model.showPalette) { CommandPalette() }
        .sheet(isPresented: Binding(get: { !model.delegateIDs.isEmpty }, set: { if !$0 { model.delegateIDs = [] } })) {
            DelegateSheet(ids: model.delegateIDs)
        }
    }
}

struct Banner: View {
    let icon: String
    let text: String
    var tint: Color = .blue
    var close: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(text).lineLimit(2)
            Spacer()
            if let close {
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
        }
        .sFont(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(0.10))
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.sidebar }, set: { if let v = $0 { model.sidebar = v } })) {
            Section {
                ForEach([SidebarItem.inbox, .today, .upcoming, .waiting, .all, .done, .materials], id: \.self) { item in
                    SidebarRow(item: item)
                }
            }
            Section("Kind") {
                ForEach(TaskKind.allCases, id: \.self) { k in SidebarRow(item: .kind(k)) }
            }
            ServersSection()
            if model.sources.contains(where: { [.github, .other].contains($0) }) {
                Section("Links") {
                    ForEach(model.sources.filter { [.github, .other].contains($0) }, id: \.self) { s in
                        SidebarRow(item: .source(s))
                    }
                }
            }
            if !model.projects.isEmpty {
                Section("Projects") {
                    ForEach(model.projects, id: \.self) { p in SidebarRow(item: .project(p)) }
                }
            }
        }
        .listStyle(.sidebar)
    }

    func relative(_ d: Date) -> String {
        let m = Int(Date().timeIntervalSince(d) / 60)
        if m < 1 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        if m < 60 * 24 { return "\(m / 60) h ago" }
        return d.formatted(date: .abbreviated, time: .omitted)
    }
}

struct SidebarRow: View {
    @EnvironmentObject var model: AppModel
    let item: SidebarItem
    var subtitle: String?
    @LocalState private var targeted = false

    var body: some View {
        let n = model.count(item)
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 0) {
                    // Sidebar lists ignore the environment font, so size titles explicitly
                    // to keep them in step with the subtitles when text is zoomed.
                    Text(item.title).sFont(.body).lineLimit(1)
                    if let subtitle { Text(subtitle).sFont(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
            } icon: {
                Image(systemName: item.icon).foregroundStyle(item == .today ? .yellow : .accentColor)
            }
            Spacer()
            if item == .today, n > model.todayLimit {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    .help("More than \(model.todayLimit) tasks in Today")
            }
            if n > 0, item != .done {
                Text("\(n)").sFont(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .tag(item)
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 5).fill(targeted ? Color.accentColor.opacity(0.25) : .clear))
        .dropDestination(for: String.self) { items, _ in
            let ids = items.compactMap(TaskDrag.ids).flatMap { $0 }
            if item == .materials {
                let texts = items.filter { TaskDrag.ids($0) == nil }
                texts.forEach { model.addMaterial(title: nil, body: $0, hint: "") }
                return !texts.isEmpty
            }
            guard !ids.isEmpty else { return false }
            switch item {
            case .today: model.setToday(true, ids: ids)
            case .project(let p): model.setProject(p, ids: ids)
            case .kind(let k): model.setKind(k, ids: ids)
            case .waiting: model.setStatus(.waiting, ids: ids)
            case .done: model.setStatus(.done, ids: ids)
            case .inbox: model.setStatus(.inbox, ids: ids)
            case .all: model.setStatus(.todo, ids: ids)
            default: return false
            }
            return true
        } isTargeted: { targeted = $0 }
    }
}

// MARK: - List

struct TaskListView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var newTitle = ""
    @FocusState private var newFocused: Bool
    @LocalState private var quickLook: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                TextField("New task — !1 #tag @tomorrow, link", text: $newTitle)
                    .textFieldStyle(.plain)
                    .focused($newFocused)
                    .onSubmit {
                        if model.add(text: newTitle) != nil { newTitle = "" }
                    }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if model.visible.isEmpty {
                EmptyState(item: model.sidebar, searching: !model.search.isEmpty)
            } else if case .done = model.sidebar {
                List(selection: $model.selection) {
                    ForEach(model.visible) { t in TaskRow(task: t).tag(t.id) }
                }
            } else if case .upcoming = model.sidebar {
                List(selection: $model.selection) {
                    ForEach(model.visible) { t in TaskRow(task: t).tag(t.id) }
                }
            } else {
                List(selection: $model.selection) {
                    ForEach(model.groups(), id: \.priority) { g in
                        Section {
                            ForEach(g.tasks) { t in
                                TaskRow(task: t)
                                    .tag(t.id)
                                    .dropDestination(for: String.self) { items, _ in
                                        drop(items, priority: g.priority, before: t.id)
                                    }
                            }
                        } header: {
                            PriorityHeader(priority: g.priority, count: g.tasks.count)
                                .dropDestination(for: String.self) { items, _ in
                                    drop(items, priority: g.priority, before: g.tasks.first?.id)
                                }
                        }
                    }
                }
                .animation(.snappy(duration: 0.25), value: model.visible.map(\.id))
            }
        }
        .modifier(TaskKeyboard(quickLook: $quickLook))
        .onDrop(of: [.url, .fileURL, .utf8PlainText, .plainText], isTargeted: nil) { providers in
            ExternalInput.load(providers, model: model)
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusNewTask)) { _ in newFocused = true }
    }

    func drop(_ items: [String], priority: Int, before: String?) -> Bool {
        let ids = items.compactMap(TaskDrag.ids).flatMap { $0 }
        if !ids.isEmpty {
            model.move(ids, toPriority: priority, before: before)
            return true
        }
        // Text or a URL from another app.
        return model.importDropped(items, priority: priority)
    }
}

extension Notification.Name {
    static let focusNewTask = Notification.Name("totododo.focusNewTask")
}

struct PriorityHeader: View {
    let priority: Int
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(PriorityStyle.color(priority)).frame(width: 8, height: 8)
            Text("P\(priority)").sFont(.headline)
            Text(PriorityStyle.name(priority)).foregroundStyle(.secondary)
            Spacer()
            Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

enum PriorityStyle {
    static func color(_ p: Int) -> Color {
        switch p {
        case 0: .red
        case 1: .orange
        case 2: .blue
        default: .gray
        }
    }

    static func name(_ p: Int) -> String {
        switch p {
        case 0: "Urgent"
        case 1: "Important"
        case 2: "Normal"
        default: "Someday"
        }
    }
}

struct EmptyState: View {
    let item: SidebarItem
    let searching: Bool

    var body: some View {
        Group {
            if searching {
                ContentUnavailableView.search
            } else {
                switch item {
                case .inbox:
                    ContentUnavailableView("Inbox is empty", systemImage: "tray", description: Text("Tasks from agents and quick entry land here."))
                case .today:
                    ContentUnavailableView("Nothing for today", systemImage: "sun.max", description: Text("Drag tasks to Today or press T."))
                case .done:
                    ContentUnavailableView("Nothing finished yet", systemImage: "checkmark.circle")
                default:
                    ContentUnavailableView("Empty", systemImage: "checklist", description: Text("Add a task with the field above."))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row

struct TaskRow: View {
    @EnvironmentObject var model: AppModel
    let task: TaskItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { model.toggleDone(task.id) } label: {
                Image(systemName: task.isOpen ? "circle" : "checkmark.circle.fill")
                    .sFont(size: 15)
                    .foregroundStyle(task.isOpen ? PriorityStyle.color(task.priority) : .green)
                    .symbolEffect(.bounce, value: model.justCompleted.contains(task.id))
            }
            .buttonStyle(.plain)
            .help(task.isOpen ? "Done (X)" : "Reopen")

            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .strikethrough(!task.isOpen)
                    .foregroundStyle(task.isOpen ? .primary : .secondary)
                    .lineLimit(2)
                meta
            }
            Spacer(minLength: 0)
            if task.today, task.isOpen {
                Image(systemName: "star.fill").foregroundStyle(.yellow).sFont(.caption)
            }
        }
        .padding(.vertical, 3)
        .opacity(model.justCompleted.contains(task.id) ? 0.5 : 1)
        .draggable(TaskDrag.payload(dragIDs)) {
            Label(dragIDs.count > 1 ? "\(dragIDs.count) tasks" : task.title, systemImage: "checklist")
                .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
        .contextMenu { TaskContextMenu(ids: dragIDs) }
    }

    /// Dragging a selected row drags the whole selection.
    var dragIDs: [String] {
        model.selection.contains(task.id) ? Array(model.selection) : [task.id]
    }

    @ViewBuilder var meta: some View {
        let outbox = model.outboxByTask[task.id] ?? []
        let showKind = task.kind == .research && model.sidebar != .kind(.research)
        let futureStart = task.startAt.flatMap { task.isOpen && !task.hasStarted() ? $0 : nil }
        let hasMeta = showKind || futureStart != nil || task.dueAt != nil || task.project != nil || !task.tags.isEmpty || !task.links.isEmpty || task.isFromAgent || !outbox.isEmpty
        if hasMeta {
            HStack(spacing: 8) {
                if showKind {
                    Label(task.kind.title, systemImage: task.kind.icon).foregroundStyle(.teal)
                }
                if let s = futureStart {
                    Label("starts \(DueFormat.short(s))", systemImage: "play").foregroundStyle(.secondary)
                }
                if let d = task.dueAt {
                    Label(DueFormat.short(d), systemImage: "calendar")
                        .foregroundStyle(task.isOverdue() ? .red : task.isDueToday() ? .orange : .secondary)
                }
                if let p = task.project {
                    Label(p, systemImage: "folder").foregroundStyle(.secondary)
                }
                ForEach(task.links) { l in SourceChip(link: l, compact: true) }
                ForEach(task.tags, id: \.self) { Text("#\($0)").foregroundStyle(.secondary) }
                if task.isFromAgent {
                    Label(task.createdBy, systemImage: "sparkles").foregroundStyle(.purple)
                }
                OutboxBadge(items: outbox)
            }
            .sFont(.caption)
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
        }
    }
}

enum DueFormat {
    static func short(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "today" }
        if cal.isDateInTomorrow(d) { return "tomorrow" }
        if cal.isDateInYesterday(d) { return "yesterday" }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}

struct SourceChip: View {
    let link: TaskLink
    var compact = false
    /// Inspector form: the external title as a link and an open button.
    var detailed = false
    @AppStorage("youtrackBaseURL") private var youtrackBase = ""
    @LocalState private var askBase = false
    @LocalState private var baseDraft = ""

    /// The link's URL, or one built from Settings for YouTrack issues imported without it.
    var target: URL? {
        if let s = link.url, let u = URL(string: s) { return u }
        let base = youtrackBase.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        if link.source == .youtrack, !base.isEmpty {
            return URL(string: "\(base)/issue/\(link.externalID)")
        }
        return nil
    }

    /// "https://x.youtrack.cloud/issue/IS-1" or "x.youtrack.cloud" → "https://x.youtrack.cloud".
    static func normalizeBase(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: "/issue/") { t = String(t[..<r.lowerBound]) }
        if !t.isEmpty, !t.contains("://") { t = "https://" + t }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func open() {
        if let u = target {
            NSWorkspace.shared.open(u)
            Log.shared.info(.ui, "open link", ["source": .string(link.source.rawValue)])
        } else if link.source == .youtrack {
            if let b = YouTrackBase.detect() {
                youtrackBase = b
                if let u = URL(string: "\(b)/issue/\(link.externalID)") { NSWorkspace.shared.open(u) }
                return
            }
            baseDraft = ""
            askBase = true
        }
    }

    var canOpen: Bool { target != nil || link.source == .youtrack }

    var body: some View {
        HStack(spacing: 6) {
            chip
            if detailed {
                if let t = link.externalTitle, !t.isEmpty {
                    Button(action: open) {
                        Text(t).lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(canOpen ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canOpen)
                    .onHover { inside in if canOpen { (inside ? NSCursor.pointingHand : NSCursor.arrow).set() } }
                    .help(t)
                }
                Spacer(minLength: 4)
                Button(action: open) { Image(systemName: "arrow.up.right.square") }
                    .buttonStyle(.borderless)
                    .disabled(!canOpen)
                    .help("Open in \(link.source.title)")
            }
        }
        .contextMenu {
            Button("Open in \(link.source.title)", action: open).disabled(!canOpen)
            if let u = target {
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(u.absoluteString, forType: .string)
                }
            }
            Button("Copy ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.externalID, forType: .string)
            }
        }
        .popover(isPresented: $askBase, arrowEdge: .bottom) { basePrompt }
    }

    var chip: some View {
        Button(action: open) {
            HStack(spacing: 3) {
                SourceIcon(source: link.source)
                Text(link.externalID.count > 24 && compact ? String(link.externalID.prefix(22)) + "…" : link.externalID)
                if link.closedInSourceAt != nil {
                    Image(systemName: "checkmark").foregroundStyle(.green)
                }
            }
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .help(target == nil && link.source == .youtrack ? "Set the YouTrack address to open issues"
              : (link.externalTitle ?? link.url ?? link.externalID) + (link.closedInSourceAt != nil ? " — closed in source" : ""))
        .disabled(!canOpen)
    }

    var basePrompt: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text("YouTrack address").sFont(.headline)
                Text("The YouTrack tools don't report the server address. Set it once and links work for every issue.")
                    .sFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("https://company.youtrack.cloud or a link to any issue", text: $baseDraft)
                    .onSubmit(saveBase)
                HStack {
                    Spacer()
                    Button("Cancel") { askBase = false }
                    Button("Save and Open", action: saveBase).keyboardShortcut(.defaultAction)
                        .disabled(URL(string: Self.normalizeBase(baseDraft))?.host == nil)
                }
            }
            .padding(14)
            .frame(width: 380)
    }
}

extension SourceChip {
    func saveBase() {
        let b = Self.normalizeBase(baseDraft)
        guard URL(string: b)?.host != nil else { return }
        youtrackBase = b
        askBase = false
        Log.shared.info(.ui, "youtrack base set", ["url": .string(b)])
        if let u = URL(string: "\(b)/issue/\(link.externalID)") { NSWorkspace.shared.open(u) }
    }
}

struct SourceIcon: View {
    let source: LinkSource

    var body: some View {
        switch source {
        case .youtrack: Text("YT").sFont(size: 8, weight: .heavy).foregroundStyle(.pink)
        case .slack: Image(systemName: "number").foregroundStyle(.purple)
        case .gdoc: Image(systemName: "doc.text").foregroundStyle(.blue)
        case .gsheet: Image(systemName: "tablecells").foregroundStyle(.green)
        case .github: Image(systemName: "chevron.left.forwardslash.chevron.right")
        case .other: Image(systemName: "link")
        }
    }
}

struct OutboxBadge: View {
    let items: [OutboxItem]

    var body: some View {
        if let failed = items.first(where: { $0.state == .failed }) {
            Label("failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                .help(failed.error ?? "")
        } else if items.contains(where: { $0.state == .claimed }) {
            Label("agent is closing…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
        } else if items.contains(where: { $0.state == .pending }) {
            Label("waiting to close in source", systemImage: "clock").foregroundStyle(.orange)
        }
    }
}

struct TaskContextMenu: View {
    @EnvironmentObject var model: AppModel
    let ids: [String]

    var body: some View {
        Button("Done / Reopen") { model.selection = Set(ids); model.toggleDoneSelected() }
        Button("Today") { model.setToday(true, ids: ids) }
        Button("Remove from Today") { model.setToday(false, ids: ids) }
        Menu("Priority") {
            ForEach(0..<4) { p in Button("P\(p) — \(PriorityStyle.name(p))") { model.setPriority(p, ids: ids) } }
        }
        Menu("Status") {
            ForEach(TaskStatus.allCases, id: \.self) { s in Button(s.title) { model.setStatus(s, ids: ids) } }
        }
        AgentMenuItems(ids: ids)
    }
}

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
        .searchable(text: $model.search, placement: .toolbar, prompt: "Поиск")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                SyncMenu()
                AgentStatusButton()
            }
            ToolbarItemGroup {
                Picker("Вид", selection: $model.mode) {
                    ForEach(ListMode.allCases, id: \.self) { m in
                        Image(systemName: m == .list ? "list.bullet" : "rectangle.split.3x1").tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .help("Список / Доска")
                Button { model.showInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                    .help("Панель деталей")
            }
        }
        .navigationTitle(model.sidebar.title)
        .sheet(isPresented: $model.showPalette) { CommandPalette() }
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
                ForEach([SidebarItem.inbox, .today, .upcoming, .waiting, .all, .done], id: \.self) { item in
                    SidebarRow(item: item)
                }
            }
            Section {
                SidebarRow(item: .materials)
            }
            if !model.sources.isEmpty {
                Section("Источники") {
                    ForEach(model.sources, id: \.self) { s in
                        SidebarRow(item: .source(s), subtitle: model.syncTimes[s].map { "обновлено \(relative($0))" })
                            .contextMenu { SourceMenu(source: s) }
                    }
                }
            }
            if !model.projects.isEmpty {
                Section("Проекты") {
                    ForEach(model.projects, id: \.self) { p in SidebarRow(item: .project(p)) }
                }
            }
        }
        .listStyle(.sidebar)
    }

    func relative(_ d: Date) -> String {
        let m = Int(Date().timeIntervalSince(d) / 60)
        if m < 1 { return "только что" }
        if m < 60 { return "\(m) мин назад" }
        if m < 60 * 24 { return "\(m / 60) ч назад" }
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
                    Text(item.title)
                    if let subtitle { Text(subtitle).sFont(.caption2).foregroundStyle(.secondary) }
                }
            } icon: {
                Image(systemName: item.icon).foregroundStyle(item == .today ? .yellow : .accentColor)
            }
            Spacer()
            if item == .today, n > model.todayLimit {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    .help("В «Сегодня» больше \(model.todayLimit) задач")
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
                TextField("Новая задача — !1 #тег @завтра, ссылка", text: $newTitle)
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
        case 0: "Срочно"
        case 1: "Важно"
        case 2: "Обычно"
        default: "Когда-нибудь"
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
                    ContentUnavailableView("Входящие пусты", systemImage: "tray", description: Text("Сюда попадают задачи от агентов и из быстрого ввода."))
                case .today:
                    ContentUnavailableView("На сегодня ничего", systemImage: "sun.max", description: Text("Перетащите задачи в «Сегодня» или нажмите T."))
                case .done:
                    ContentUnavailableView("Пока ничего не закрыто", systemImage: "checkmark.circle")
                default:
                    ContentUnavailableView("Пусто", systemImage: "checklist", description: Text("Добавьте задачу полем сверху."))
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
            .help(task.isOpen ? "Готово (X)" : "Вернуть")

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
            Label(dragIDs.count > 1 ? "\(dragIDs.count) задачи" : task.title, systemImage: "checklist")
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
        let hasMeta = task.dueAt != nil || task.project != nil || !task.tags.isEmpty || !task.links.isEmpty || task.isFromAgent || !outbox.isEmpty
        if hasMeta {
            HStack(spacing: 8) {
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
        if cal.isDateInToday(d) { return "сегодня" }
        if cal.isDateInTomorrow(d) { return "завтра" }
        if cal.isDateInYesterday(d) { return "вчера" }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}

struct SourceChip: View {
    let link: TaskLink
    var compact = false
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

    var body: some View {
        Button {
            if let u = target {
                NSWorkspace.shared.open(u)
            } else if link.source == .youtrack {
                baseDraft = ""
                askBase = true
            }
        } label: {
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
        .help(target == nil && link.source == .youtrack ? "Укажите адрес YouTrack, чтобы открывать задачи"
              : (link.externalTitle ?? link.url ?? link.externalID) + (link.closedInSourceAt != nil ? " — закрыто в источнике" : ""))
        .disabled(target == nil && link.source != .youtrack)
        .popover(isPresented: $askBase, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Адрес YouTrack").sFont(.headline)
                Text("Инструменты YouTrack не сообщают адрес сервера. Укажите его один раз — ссылки заработают у всех задач.")
                    .sFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("https://company.youtrack.cloud или ссылка на любую задачу", text: $baseDraft)
                    .onSubmit(saveBase)
                HStack {
                    Spacer()
                    Button("Отмена") { askBase = false }
                    Button("Сохранить и открыть", action: saveBase).keyboardShortcut(.defaultAction)
                        .disabled(URL(string: Self.normalizeBase(baseDraft))?.host == nil)
                }
            }
            .padding(14)
            .frame(width: 380)
        }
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
            Label("ошибка", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                .help(failed.error ?? "")
        } else if items.contains(where: { $0.state == .claimed }) {
            Label("агент закрывает…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
        } else if items.contains(where: { $0.state == .pending }) {
            Label("ждёт закрытия в источнике", systemImage: "clock").foregroundStyle(.orange)
        }
    }
}

struct TaskContextMenu: View {
    @EnvironmentObject var model: AppModel
    let ids: [String]

    var body: some View {
        Button("Готово / вернуть") { model.selection = Set(ids); model.toggleDoneSelected() }
        Button("Сегодня") { model.setToday(true, ids: ids) }
        Button("Убрать из «Сегодня»") { model.setToday(false, ids: ids) }
        Menu("Приоритет") {
            ForEach(0..<4) { p in Button("P\(p) — \(PriorityStyle.name(p))") { model.setPriority(p, ids: ids) } }
        }
        Menu("Статус") {
            ForEach(TaskStatus.allCases, id: \.self) { s in Button(s.title) { model.setStatus(s, ids: ids) } }
        }
        AgentMenuItems(ids: ids)
    }
}

import AgentRunner
import AppKit
import Core
import MCPServer
import SwiftUI

struct PaletteItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let shortcut: String
    let run: @MainActor () -> Void
}

/// ⌘K: commands and tasks, filtered as you type; ↑↓ and ↩.
struct CommandPalette: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var runner: AgentRunner
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @LocalState private var query = ""
    @LocalState private var index = 0
    @FocusState private var focused: Bool

    var commands: [PaletteItem] {
        var c: [PaletteItem] = [
            PaletteItem(id: "new", title: "New Task", subtitle: "", icon: "plus", shortcut: "⌘N") {
                NotificationCenter.default.post(name: .focusNewTask, object: nil)
            },
            PaletteItem(id: "quick", title: "Quick entry", subtitle: "", icon: "bolt", shortcut: HotKeyCombo.saved.display) {
                QuickEntryController.shared.show()
            },
            PaletteItem(id: "material", title: "New material (transcript, notes)", subtitle: "", icon: "doc.on.clipboard", shortcut: "") {
                model.sidebar = .materials
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NotificationCenter.default.post(name: .newMaterial, object: nil) }
            },
            PaletteItem(id: "sync", title: "Sync all sources", subtitle: "agent", icon: "arrow.triangle.2.circlepath", shortcut: "") {
                runner.sync()
            },
            PaletteItem(id: "outbox", title: "Close in sources now", subtitle: "agent", icon: "paperplane", shortcut: "") {
                try? runner.store.releaseDeferredOutbox()
                runner.enqueueOutboxRun()
            },
            PaletteItem(id: "triage", title: "Plan the day", subtitle: "agent: daily-triage", icon: "sun.max", shortcut: "") {
                if let p = runner.profile {
                    runner.enqueue(RunRequest(profileID: p.id, trigger: "manual", title: "Daily triage", prompt: AgentPrompts.dailyTriage.text))
                }
            },
            PaletteItem(id: "agent", title: "Agent window", subtitle: "", icon: "sparkles", shortcut: "") { openWindow(id: "agent") },
            PaletteItem(id: "connect", title: "Connect AI", subtitle: "", icon: "link", shortcut: "") { openWindow(id: "connect") },
            PaletteItem(id: "list", title: "View: List", subtitle: "", icon: "list.bullet", shortcut: "⌥⌘1") { model.mode = .list },
            PaletteItem(id: "board", title: "View: Board", subtitle: "", icon: "rectangle.split.3x1", shortcut: "⌥⌘2") { model.mode = .board },
            PaletteItem(id: "calendar", title: "View: Calendar", subtitle: "", icon: "calendar", shortcut: "⌥⌘3") { model.mode = .calendar },
            PaletteItem(id: "undo", title: "Undo last action", subtitle: "", icon: "arrow.uturn.backward", shortcut: "⌘Z") { model.undo() },
        ]
        let places: [SidebarItem] = [.inbox, .today, .upcoming, .waiting, .all, .done] + model.sources.map(SidebarItem.source) + model.projects.map(SidebarItem.project)
        for p in places {
            c.append(PaletteItem(id: "go-\(p.title)", title: "Go to: \(p.title)", subtitle: "\(model.count(p))", icon: p.icon, shortcut: "") {
                model.sidebar = p
            })
        }
        if !model.selection.isEmpty {
            c.insert(contentsOf: [
                PaletteItem(id: "done", title: "Done / reopen selected", subtitle: "", icon: "checkmark.circle", shortcut: "X") { model.toggleDoneSelected() },
                PaletteItem(id: "today", title: "Toggle Today", subtitle: "", icon: "star", shortcut: "T") { model.toggleTodaySelected() },
                PaletteItem(id: "assign", title: "Delegate to Agent", subtitle: "", icon: "sparkles", shortcut: "") {
                    // Let the palette sheet finish closing before the next one opens.
                    let ids = Array(model.selection)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.delegateIDs = ids }
                },
            ], at: 0)
        }
        return c
    }

    var items: [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let cmds = q.isEmpty ? commands : commands.filter { $0.title.localizedCaseInsensitiveContains(q) }
        guard !q.isEmpty else { return cmds }
        let tasks = model.tasks.filter { t in
            t.title.localizedCaseInsensitiveContains(q) || t.links.contains { $0.externalID.localizedCaseInsensitiveContains(q) }
        }
        .sorted { ($0.isOpen ? 0 : 1, $0.priority) < ($1.isOpen ? 0 : 1, $1.priority) }
        .prefix(30)
        .map { t in
            PaletteItem(id: "task-\(t.id)", title: t.title, subtitle: t.isOpen ? t.status.title : "done", icon: t.isOpen ? "circle" : "checkmark.circle",
                        shortcut: "P\(t.priority)") {
                model.sidebar = t.isOpen ? (t.status == .inbox ? .inbox : .all) : .done
                model.selection = [t.id]
                model.showInspector = true
            }
        }
        return cmds + tasks
    }

    var body: some View {
        let list = items
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Command or task", text: $query)
                    .textFieldStyle(.plain)
                    .sFont(.title3)
                    .focused($focused)
                    .onSubmit { run(list) }
            }
            .padding(12)
            Divider()
            ScrollViewReader { proxy in
                List(Array(list.enumerated()), id: \.element.id) { i, item in
                    HStack {
                        Image(systemName: item.icon).frame(width: 18).foregroundStyle(.secondary)
                        Text(item.title).lineLimit(1)
                        if !item.subtitle.isEmpty { Text(item.subtitle).foregroundStyle(.secondary).lineLimit(1) }
                        Spacer()
                        Text(item.shortcut).sFont(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(i == index ? Color.accentColor.opacity(0.2) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { index = i; run(list) }
                    .id(i)
                }
                .listStyle(.plain)
                .onChange(of: index) { _, i in proxy.scrollTo(i) }
            }
        }
        .frame(width: 560, height: 420)
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in index = 0 }
        .onKeyPress(.downArrow) { index = min(index + 1, max(0, list.count - 1)); return .handled }
        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    func run(_ list: [PaletteItem]) {
        guard list.indices.contains(index) else { return }
        let item = list[index]
        Log.shared.info(.ui, "palette", ["command": .string(item.id)])
        dismiss()
        DispatchQueue.main.async { item.run() }
    }
}


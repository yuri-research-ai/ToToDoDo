import AppKit
import Core
import SwiftUI

/// Single-key shortcuts on the task list: j/k, x, 1–4, t, space.
struct TaskKeyboard: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Binding var quickLook: String?

    func body(content: Content) -> some View {
        content
            .onKeyPress(characters: CharacterSet(charactersIn: "jkxt1234 "), phases: .down) { press in
                guard press.modifiers.isEmpty || press.modifiers == .shift else { return .ignored }
                // Typing in a field or the notes editor: the keys are text, not shortcuts.
                if NSApp.keyWindow?.firstResponder is NSText { return .ignored }
                switch press.characters {
                case "j": step(1)
                case "k": step(-1)
                case "x": model.toggleDoneSelected()
                case "t": model.toggleTodaySelected()
                case "1", "2", "3", "4":
                    guard !model.selection.isEmpty, let n = Int(press.characters) else { return .ignored }
                    model.setPriority(n - 1)
                case " ":
                    guard let id = model.selection.first else { return .ignored }
                    quickLook = quickLook == nil ? id : nil
                default: return .ignored
                }
                return .handled
            }
            .sheet(item: Binding(get: { quickLook.map(QuickLookID.init) }, set: { quickLook = $0?.id })) { q in
                if let t = model.task(q.id) { QuickLookView(task: t) }
            }
    }

    func step(_ d: Int) {
        let ids = model.mode == .list && !isFlat ? model.groups().flatMap { $0.tasks.map(\.id) } : model.visible.map(\.id)
        guard !ids.isEmpty else { return }
        let cur = model.selection.first.flatMap { ids.firstIndex(of: $0) }
        let next = cur.map { max(0, min(ids.count - 1, $0 + d)) } ?? (d > 0 ? 0 : ids.count - 1)
        model.selection = [ids[next]]
    }

    var isFlat: Bool {
        switch model.sidebar {
        case .done, .upcoming: true
        default: false
        }
    }
}

struct QuickLookID: Identifiable { let id: String }

struct QuickLookView: View {
    let task: TaskItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(PriorityStyle.color(task.priority)).frame(width: 10, height: 10)
                Text(task.title).sFont(.title2, weight: .semibold)
            }
            HStack(spacing: 8) {
                Text(task.status.title)
                if let d = task.dueAt { Text("due \(DueFormat.short(d))") }
                if let p = task.project { Text(p) }
            }
            .sFont(.callout).foregroundStyle(.secondary)
            if !task.links.isEmpty {
                HStack { ForEach(task.links) { SourceChip(link: $0) } }
            }
            ScrollView {
                Text((try? AttributedString(markdown: task.notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(task.notes))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(width: 520, height: 380, alignment: .topLeading)
        .onKeyPress(.space) { dismiss(); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }
}

extension AppModel {
    /// Text or URLs dropped from another app become tasks.
    @discardableResult
    func importDropped(_ items: [String], priority: Int? = nil) -> Bool {
        var made = false
        for raw in items {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, TaskDrag.ids(text) == nil else { continue }
            if let created = importText(text, priority: priority) {
                made = true
                selection = [created.id]
            }
        }
        return made
    }

    @discardableResult
    func importText(_ text: String, priority: Int? = nil, title: String? = nil, kind: TaskKind? = nil) -> TaskItem? {
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
        var draft = TaskItem(title: "")
        if let kind { draft.kind = kind } else if case .kind(let k) = sidebar { draft.kind = k }
        if let p = priority { draft.priority = p }
        if let link = LinkExtractor.link(from: firstLine), firstLine.split(separator: " ").count == 1 {
            // A bare URL: the link is the point; use a readable title.
            draft.title = title ?? Self.titleFor(link: link)
            if text.contains("\n") { draft.notes = text }
            draft.status = .inbox
            var created: TaskItem?
            do {
                if let existing = try store.task(source: link.source, externalID: link.externalID) {
                    if let kind, existing.kind != kind { setKind(kind, ids: [existing.id]) }
                    selection = [existing.id]
                    return existing
                }
                let trace = Trace.new()
                Log.shared.info(.ui, "drop_import", ["kind": "url", "source": .string(link.source.rawValue)], trace: trace)
                created = try store.create(draft, links: [link], trace: trace)
            } catch {
                lastError = "\(error)"
            }
            reload()
            return created
        }
        // Plain text: first line is the title, the whole text goes to notes.
        let e = QuickEntry.parse(String(firstLine.prefix(200)))
        draft.title = title ?? (e.title.isEmpty ? String(firstLine.prefix(120)) : e.title)
        if text.count > firstLine.count { draft.notes = text }
        draft.tags = e.tags
        draft.status = .inbox
        var created: TaskItem?
        do {
            let trace = Trace.new()
            Log.shared.info(.ui, "drop_import", ["kind": "text"], trace: trace)
            created = try store.create(draft, links: e.links, trace: trace)
        } catch {
            lastError = "\(error)"
        }
        reload()
        return created
    }

    static func titleFor(link: LinkDraft) -> String {
        switch link.source {
        case .youtrack, .github: return "\(link.source.title) \(link.externalID)"
        case .slack: return "Slack message"
        case .gdoc: return "Google Doc"
        case .gsheet: return "Google Sheet"
        case .other: return URL(string: link.url ?? "")?.host ?? link.externalID
        }
    }
}

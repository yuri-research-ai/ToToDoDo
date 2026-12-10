import AppKit
import Core
import SwiftUI

/// Columns by status; drag cards between columns to change status.
struct BoardView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var quickLook: String?

    static let columns: [TaskStatus] = [.inbox, .todo, .doing, .waiting, .done]

    func cards(_ s: TaskStatus) -> [TaskItem] {
        if s == .done {
            // Recently finished only; the full archive is in "Готово".
            let since = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
            let base: [TaskItem]
            if case .done = model.sidebar { base = model.visible } else { base = model.tasks }
            return base.filter { $0.status == .done && ($0.completedAt ?? .distantPast) > since }
                .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
                .prefix(30).map { $0 }
        }
        let base: [TaskItem]
        if case .done = model.sidebar { base = model.tasks.filter(\.isOpen) } else { base = model.visible }
        return base.filter { $0.status == s }
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Self.columns, id: \.self) { s in
                    BoardColumn(status: s, cards: cards(s))
                }
            }
            .padding(12)
        }
        .modifier(TaskKeyboard(quickLook: $quickLook))
        .focusable()
        .focusEffectDisabled()
        .onDrop(of: [.url, .fileURL, .utf8PlainText, .plainText], isTargeted: nil) { providers in
            ExternalInput.load(providers, model: model)
        }
    }
}

struct BoardColumn: View {
    @EnvironmentObject var model: AppModel
    let status: TaskStatus
    let cards: [TaskItem]
    @LocalState private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(status.title).sFont(.headline)
                Text("\(cards.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, 4)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(cards) { t in
                        BoardCard(task: t)
                            .dropDestination(for: String.self) { items, _ in drop(items, before: t.id) }
                            .transition(.asymmetric(insertion: .scale(scale: 0.95).combined(with: .opacity), removal: .opacity))
                    }
                    Color.clear.frame(height: 40)
                        .dropDestination(for: String.self) { items, _ in drop(items, before: nil) }
                }
                .animation(.snappy(duration: 0.25), value: cards.map(\.id))
            }
        }
        .padding(10)
        .frame(width: 260)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 10).fill(targeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)))
        .dropDestination(for: String.self) { items, _ in drop(items, before: nil) } isTargeted: { targeted = $0 }
    }

    func drop(_ items: [String], before: String?) -> Bool {
        let ids = items.compactMap(TaskDrag.ids).flatMap { $0 }
        guard !ids.isEmpty else { return model.importDropped(items) }
        model.moveOnBoard(ids, to: status, before: before, columnOrder: cards.map(\.id))
        return true
    }
}

struct BoardCard: View {
    @EnvironmentObject var model: AppModel
    let task: TaskItem

    var selected: Bool { model.selection.contains(task.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Button { model.toggleDone(task.id) } label: {
                    Image(systemName: task.isOpen ? "circle" : "checkmark.circle.fill")
                        .foregroundStyle(task.isOpen ? PriorityStyle.color(task.priority) : .green)
                        .symbolEffect(.bounce, value: model.justCompleted.contains(task.id))
                }
                .buttonStyle(.plain)
                Text(task.title).lineLimit(3).strikethrough(!task.isOpen)
                Spacer(minLength: 0)
                if task.today, task.isOpen { Image(systemName: "star.fill").foregroundStyle(.yellow).sFont(.caption) }
            }
            HStack(spacing: 6) {
                Text("P\(task.priority)").sFont(.caption, weight: .semibold).foregroundStyle(PriorityStyle.color(task.priority))
                if let d = task.dueAt {
                    Label(DueFormat.short(d), systemImage: "calendar").sFont(.caption)
                        .foregroundStyle(task.isOverdue() ? .red : .secondary)
                }
                ForEach(task.links) { SourceChip(link: $0, compact: true).sFont(.caption) }
                if task.isFromAgent { Image(systemName: "sparkles").foregroundStyle(.purple).sFont(.caption) }
            }
            .lineLimit(1)
            OutboxBadge(items: model.outboxByTask[task.id] ?? []).sFont(.caption)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.15), lineWidth: selected ? 2 : 1))
        .opacity(model.justCompleted.contains(task.id) ? 0.5 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                if selected { model.selection.remove(task.id) } else { model.selection.insert(task.id) }
            } else if NSEvent.modifierFlags.contains(.shift), let anchor = model.selection.first,
                      let a = model.visible.firstIndex(where: { $0.id == anchor }), let b = model.visible.firstIndex(where: { $0.id == task.id }) {
                model.selection = Set(model.visible[min(a, b)...max(a, b)].map(\.id))
            } else {
                model.selection = [task.id]
            }
        }
        .draggable(TaskDrag.payload(model.selection.contains(task.id) ? Array(model.selection) : [task.id])) {
            Text(task.title).padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
        .contextMenu { TaskContextMenu(ids: model.selection.contains(task.id) ? Array(model.selection) : [task.id]) }
    }
}

extension AppModel {
    /// Board drop: change status, and keep the order the user dropped in.
    func moveOnBoard(_ ids: [String], to status: TaskStatus, before target: String?, columnOrder: [String]) {
        let column = columnOrder.filter { !ids.contains($0) }.compactMap(task)
        var next: TaskItem?
        var prev: TaskItem?
        if let target, let i = column.firstIndex(where: { $0.id == target }) {
            next = column[i]
            prev = i > 0 ? column[i - 1] : nil
        } else {
            prev = column.last
        }
        let wasDone = ids.compactMap(task).contains { !$0.isOpen }
        if status == .done {
            for id in ids where task(id)?.isOpen == true {
                justCompleted.insert(id)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.justCompleted.remove(id) }
            }
        }
        performBoard(ids: ids, status: status, prev: prev, next: next, reopened: wasDone && status.isOpen)
    }

    private func performBoard(ids: [String], status: TaskStatus, prev: TaskItem?, next: TaskItem?, reopened: Bool) {
        let trace = Trace.new()
        let pendingBefore = store.outboxPendingCount()
        Log.shared.info(.ui, "board_move", ["count": .int(ids.count), "status": .string(status.rawValue)], trace: trace)
        do {
            // Neighbours in a column may sit in different priority groups; only
            // order by sort key when they share the moved task's priority.
            var after = prev?.sortKey
            for id in ids {
                guard let t = task(id) else { continue }
                var patch = TaskPatch(status: status)
                let upper = next?.priority == t.priority ? next?.sortKey : nil
                let lower = prev?.priority == t.priority ? after : nil
                if lower != nil || upper != nil {
                    let key = FractionalIndex.between(lower, upper)
                    patch.sortKey = key
                    after = key
                }
                try store.update(id: id, patch, trace: trace)
            }
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        reload()
        if store.outboxPendingCount() != pendingBefore { onOutboxChanged?() }
    }
}

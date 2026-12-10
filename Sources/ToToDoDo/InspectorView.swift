import AppKit
import Core
import SwiftUI

struct InspectorView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let t = model.selectedTask {
            TaskDetail(task: t).id(t.id)
        } else if model.selection.count > 1 {
            MultiSelectionPanel()
        } else {
            ContentUnavailableView("Нет выбранной задачи", systemImage: "sidebar.right")
        }
    }
}

struct MultiSelectionPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Выбрано: \(model.selection.count)") {
                Button("Готово / вернуть") { model.toggleDoneSelected() }
                Button("Сегодня вкл/выкл") { model.toggleTodaySelected() }
                Picker("Приоритет", selection: Binding(get: { -1 }, set: { if $0 >= 0 { model.setPriority($0) } })) {
                    Text("—").tag(-1)
                    ForEach(0..<4) { Text("P\($0)").tag($0) }
                }
                Picker("Статус", selection: Binding(get: { Optional<TaskStatus>.none }, set: { s in if let s { model.setStatus(s, ids: Array(model.selection)) } })) {
                    Text("—").tag(Optional<TaskStatus>.none)
                    ForEach(TaskStatus.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct TaskDetail: View {
    @EnvironmentObject var model: AppModel
    let task: TaskItem

    @LocalState private var title = ""
    @LocalState private var notes = ""
    @LocalState private var project = ""
    @LocalState private var tags = ""
    @LocalState private var newLink = ""
    @LocalState private var events: [TaskEvent] = []

    var body: some View {
        Form {
            Section {
                TextField("Название", text: $title, axis: .vertical)
                    .sFont(.title3, weight: .semibold)
                    .onSubmit(saveTitle)
                    .onChange(of: title) { _, _ in }
                HStack {
                    Picker("Статус", selection: Binding(get: { task.status }, set: { model.update(task.id, TaskPatch(status: $0), op: "status") })) {
                        ForEach(TaskStatus.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Picker("Приоритет", selection: Binding(get: { task.priority }, set: { model.setPriority($0, ids: [task.id]) })) {
                    ForEach(0..<4) { p in Text("P\(p) — \(PriorityStyle.name(p))").tag(p) }
                }
                if task.priorityLocked {
                    LabeledContent("") {
                        Button("Разрешить агенту менять приоритет") { model.update(task.id, TaskPatch(priorityLocked: false), op: "unlock_priority") }
                            .buttonStyle(.link).sFont(.caption)
                    }
                }
                Toggle("Сегодня", isOn: Binding(get: { task.today }, set: { model.update(task.id, TaskPatch(today: $0), op: $0 ? "today_on" : "today_off") }))
                DueRow(task: task)
                TextField("Проект", text: $project).onSubmit(saveProject)
                TextField("Теги", text: $tags, prompt: Text("через пробел")).onSubmit(saveTags)
            }

            Section("Заметки") {
                TextEditor(text: $notes)
                    .sFont(.body)
                    .frame(minHeight: 120)
                    .scrollContentBackground(.hidden)
            }

            Section("Источники") {
                ForEach(task.links) { l in
                    LinkRow(link: l, outbox: (model.outboxByTask[task.id] ?? []).filter { $0.linkID == l.id })
                }
                HStack {
                    TextField("Добавить ссылку", text: $newLink).onSubmit(addLink)
                    Button("Добавить", action: addLink).disabled(URL(string: newLink)?.host == nil)
                }
            }

            AgentTaskSection(task: task)

            Section("Активность") {
                ForEach(events) { e in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: e.actor == TaskStore.userActor ? "person" : "sparkles")
                            .foregroundStyle(e.actor == TaskStore.userActor ? Color.secondary : .purple)
                        VStack(alignment: .leading) {
                            Text(e.summary.isEmpty ? e.kind : e.summary).strikethrough(e.undone)
                            Text("\(e.actor) · \(e.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                .sFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Создана", value: "\(task.createdBy), \(task.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .sFont(.caption)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onChange(of: task) { _, _ in load() }
        .onDisappear(perform: saveAll)
        .onChange(of: notes) { _, new in debounceNotes(new) }
    }

    func load() {
        title = task.title
        if notes != task.notes { notes = task.notes }
        project = task.project ?? ""
        tags = task.tags.joined(separator: " ")
        events = (try? model.store.events(taskID: task.id, limit: 50)) ?? []
    }

    func saveTitle() {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, t != task.title { model.update(task.id, TaskPatch(title: t), op: "rename") }
    }

    func saveProject() {
        let p = project.trimmingCharacters(in: .whitespaces)
        if p != (task.project ?? "") { model.update(task.id, TaskPatch(project: .some(p.isEmpty ? nil : p)), op: "project") }
    }

    func saveTags() {
        let t = tags.split(separator: " ").map(String.init)
        if t != task.tags { model.update(task.id, TaskPatch(tags: t), op: "tags") }
    }

    @LocalState private var notesWork: DispatchWorkItem?

    func debounceNotes(_ new: String) {
        notesWork?.cancel()
        guard new != task.notes else { return }
        let id = task.id
        let w = DispatchWorkItem { [model] in
            if model.task(id)?.notes != new { model.update(id, TaskPatch(notes: new), op: "notes") }
        }
        notesWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: w)
    }

    func saveAll() {
        saveTitle()
        saveProject()
        saveTags()
        notesWork?.perform()
        notesWork = nil
    }

    func addLink() {
        guard let u = URL(string: newLink.trimmingCharacters(in: .whitespaces)), u.host != nil else { return }
        model.addLink(u, to: task.id)
        newLink = ""
    }
}

struct DueRow: View {
    @EnvironmentObject var model: AppModel
    let task: TaskItem

    var body: some View {
        HStack {
            if let d = task.dueAt {
                DatePicker("Срок", selection: Binding(get: { d }, set: { model.update(task.id, TaskPatch(dueAt: .some($0)), op: "due") }),
                           displayedComponents: .date)
                Button { model.update(task.id, TaskPatch(dueAt: .some(nil)), op: "due_clear") } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            } else {
                LabeledContent("Срок") {
                    HStack {
                        Button("Сегодня") { setDue(0) }
                        Button("Завтра") { setDue(1) }
                        Button("Через неделю") { setDue(7) }
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }

    func setDue(_ days: Int) {
        let d = Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: Date()))
        model.update(task.id, TaskPatch(dueAt: .some(d)), op: "due")
    }
}

struct LinkRow: View {
    @EnvironmentObject var model: AppModel
    let link: TaskLink
    let outbox: [OutboxItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SourceChip(link: link)
                if let t = link.externalTitle { Text(t).lineLimit(1).foregroundStyle(.secondary) }
                Spacer()
                Button { model.removeLink(link) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Отвязать")
            }
            if let c = link.closedInSourceAt {
                Text("Закрыто в \(link.source.title) \(c.formatted(date: .abbreviated, time: .shortened))")
                    .sFont(.caption).foregroundStyle(.green)
            }
            ForEach(outbox.filter { $0.state != .done }) { o in
                HStack {
                    OutboxBadge(items: [o]).sFont(.caption)
                    if let e = o.error { Text(e).sFont(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    Spacer()
                    if o.state == .failed {
                        Button("Повторить") { model.retryOutbox(o) }.buttonStyle(.link).sFont(.caption)
                    }
                }
            }
        }
    }
}

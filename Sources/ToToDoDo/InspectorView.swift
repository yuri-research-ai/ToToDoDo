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
            ContentUnavailableView("No task selected", systemImage: "sidebar.right")
        }
    }
}

struct MultiSelectionPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Selected: \(model.selection.count)") {
                Button("Done / Reopen") { model.toggleDoneSelected() }
                Button("Toggle Today") { model.toggleTodaySelected() }
                Picker("Kind", selection: Binding(get: { Optional<TaskKind>.none }, set: { k in if let k { model.setKind(k, ids: Array(model.selection)) } })) {
                    Text("—").tag(Optional<TaskKind>.none)
                    ForEach(TaskKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                Picker("Priority", selection: Binding(get: { -1 }, set: { if $0 >= 0 { model.setPriority($0) } })) {
                    Text("—").tag(-1)
                    ForEach(0..<4) { Text("P\($0)").tag($0) }
                }
                Picker("Status", selection: Binding(get: { Optional<TaskStatus>.none }, set: { s in if let s { model.setStatus(s, ids: Array(model.selection)) } })) {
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
                TextField("Title", text: $title, axis: .vertical)
                    .sFont(.title3, weight: .semibold)
                    .onSubmit(saveTitle)
                    .onChange(of: title) { _, _ in }
                HStack {
                    Picker("Status", selection: Binding(get: { task.status }, set: { model.update(task.id, TaskPatch(status: $0), op: "status") })) {
                        ForEach(TaskStatus.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Picker("Kind", selection: Binding(get: { task.kind }, set: { model.setKind($0, ids: [task.id]) })) {
                    ForEach(TaskKind.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Priority", selection: Binding(get: { task.priority }, set: { model.setPriority($0, ids: [task.id]) })) {
                    ForEach(0..<4) { p in Text("P\(p) — \(PriorityStyle.name(p))").tag(p) }
                }
                if task.priorityLocked {
                    LabeledContent("") {
                        Button("Let the agent change the priority") { model.update(task.id, TaskPatch(priorityLocked: false), op: "unlock_priority") }
                            .buttonStyle(.link).sFont(.caption)
                    }
                }
                Toggle("Today", isOn: Binding(get: { task.today }, set: { model.update(task.id, TaskPatch(today: $0), op: $0 ? "today_on" : "today_off") }))
                DueRow(task: task)
                StartRow(task: task)
                TextField("Project", text: $project).onSubmit(saveProject)
                TextField("Tags", text: $tags, prompt: Text("space-separated")).onSubmit(saveTags)
            }

            Section("Notes") {
                TextEditor(text: $notes)
                    .sFont(.body)
                    .frame(minHeight: 120)
                    .scrollContentBackground(.hidden)
            }

            Section("Sources") {
                ForEach(task.links) { l in
                    LinkRow(link: l, outbox: (model.outboxByTask[task.id] ?? []).filter { $0.linkID == l.id })
                }
                HStack {
                    TextField("Add link", text: $newLink).onSubmit(addLink)
                    Button("Add", action: addLink).disabled(URL(string: newLink)?.host == nil)
                }
            }

            AgentTaskSection(task: task)

            Section("Activity") {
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
                LabeledContent("Created", value: "\(task.createdBy), \(task.createdAt.formatted(date: .abbreviated, time: .shortened))")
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
                DatePicker("Due", selection: Binding(get: { d }, set: { model.update(task.id, TaskPatch(dueAt: .some($0)), op: "due") }),
                           displayedComponents: .date)
                Button { model.update(task.id, TaskPatch(dueAt: .some(nil)), op: "due_clear") } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            } else {
                LabeledContent("Due") {
                    HStack {
                        Button("Today") { setDue(0) }
                        Button("Tomorrow") { setDue(1) }
                        Button("In a week") { setDue(7) }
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

/// Start date: from that day the task is in Today.
struct StartRow: View {
    @EnvironmentObject var model: AppModel
    let task: TaskItem

    var body: some View {
        HStack {
            if let d = task.startAt {
                DatePicker("Start", selection: Binding(get: { d }, set: { model.update(task.id, TaskPatch(startAt: .some(Calendar.current.startOfDay(for: $0))), op: "start") }),
                           displayedComponents: .date)
                Button { model.update(task.id, TaskPatch(startAt: .some(nil)), op: "start_clear") } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            } else {
                LabeledContent("Start") {
                    HStack {
                        Button("Tomorrow") { set(1) }
                        Button("Next Monday") { setNextMonday() }
                        Button("In a week") { set(7) }
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .help("From the start date the task shows up in Today")
    }

    func set(_ days: Int) {
        let d = Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: Date()))
        model.update(task.id, TaskPatch(startAt: .some(d)), op: "start")
    }

    func setNextMonday() {
        let cal = Calendar.current
        let d = cal.nextDate(after: Date(), matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)
        model.update(task.id, TaskPatch(startAt: .some(d.map { cal.startOfDay(for: $0) })), op: "start")
    }
}

struct LinkRow: View {
    @EnvironmentObject var model: AppModel
    let link: TaskLink
    let outbox: [OutboxItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SourceChip(link: link, detailed: true)
                Button { model.removeLink(link) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Unlink")
            }
            if !link.primary {
                Text("Related — another task mirrors \(link.externalID); closing this one won't close it in \(link.source.title).")
                    .sFont(.caption).foregroundStyle(.secondary)
            }
            if let c = link.closedInSourceAt {
                Text("Closed in \(link.source.title) \(c.formatted(date: .abbreviated, time: .shortened))")
                    .sFont(.caption).foregroundStyle(.green)
            }
            ForEach(outbox.filter { $0.state != .done }) { o in
                HStack {
                    OutboxBadge(items: [o]).sFont(.caption)
                    if let e = o.error { Text(e).sFont(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    Spacer()
                    if o.state == .failed {
                        Button("Retry") { model.retryOutbox(o) }.buttonStyle(.link).sFont(.caption)
                    }
                }
            }
        }
    }
}

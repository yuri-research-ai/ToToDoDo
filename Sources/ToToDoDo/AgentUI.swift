import AgentRunner
import AppKit
import Core
import SwiftUI

// MARK: - Agent window

struct AgentWindow: View {
    @EnvironmentObject var runner: AgentRunner
    @LocalState private var selected: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selected) {
                if let c = runner.current {
                    Section("Сейчас") { RunRow(record: c.record, live: true).tag(c.id) }
                }
                if !runner.queue.isEmpty {
                    Section("Очередь") {
                        ForEach(runner.queue) { q in
                            HStack {
                                Image(systemName: "clock").foregroundStyle(.secondary)
                                Text(q.title).lineLimit(1)
                                Spacer()
                                Button { runner.cancelQueued(q.id) } label: { Image(systemName: "xmark.circle") }
                                    .buttonStyle(.borderless).help("Убрать из очереди")
                            }
                        }
                    }
                }
                Section("История") {
                    ForEach(runner.history.filter { $0.id != runner.current?.id }) { r in RunRow(record: r, live: false).tag(r.id) }
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 290)
        } detail: {
            VStack(spacing: 0) {
                ForEach(runner.permissions) { p in PermissionCard(request: p) }
                if let c = runner.current, selected == nil || selected == c.id {
                    LiveRunView(run: c)
                } else if let id = selected, let r = runner.history.first(where: { $0.id == id }) {
                    HistoryRunView(record: r)
                } else {
                    ContentUnavailableView("Агент не запущен", systemImage: "sparkles",
                                           description: Text("Запуски появляются после действий в списке, по кнопке «Синхронизировать» и «Поручить агенту»."))
                }
            }
        }
        .toolbar {
            ToolbarItemGroup {
                SyncMenu()
                if runner.isBusy {
                    Button(role: .destructive) { runner.stop() } label: { Label("Остановить", systemImage: "stop.fill") }
                }
            }
        }
        .navigationTitle("Агент")
        .frame(minWidth: 820, minHeight: 520)
    }
}

struct RunRow: View {
    let record: AgentRunRecord
    let live: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RunStatusIcon(status: record.status)
            VStack(alignment: .leading, spacing: 2) {
                Text(RunTitle.of(record)).lineLimit(1)
                Text("\(record.profile) · \(record.createdAt.formatted(date: .abbreviated, time: .shortened))\(record.duration.map { " · \(Int($0)) с" } ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
                if let e = record.error, !live { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
            }
        }
    }
}

enum RunTitle {
    static func of(_ r: AgentRunRecord) -> String {
        if let line = r.prompt.split(separator: "\n").first(where: { $0.hasPrefix("# ") }) {
            return String(line.dropFirst(2))
        }
        switch r.trigger {
        case "outbox": return "Закрыть в источниках"
        case "assign": return "Поручение"
        default: return r.trigger
        }
    }
}

struct RunStatusIcon: View {
    let status: AgentRunStatus

    var body: some View {
        switch status {
        case .running: ProgressView().controlSize(.small)
        case .waitingPermission: Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "stop.circle").foregroundStyle(.secondary)
        case .timedOut: Image(systemName: "timer").foregroundStyle(.red)
        }
    }
}

struct LiveRunView: View {
    @ObservedObject var run: LiveRun

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                RunStatusIcon(status: run.record.status)
                Text(RunTitle.of(run.record)).font(.headline)
                Spacer()
                Button("Лог") { NSWorkspace.shared.activateFileViewerSelecting([run.logURL]) }
            }
            .padding(10)
            Divider()
            ScrollViewReader { proxy in
                List(run.steps) { s in StepRow(step: s).id(s.id) }
                    .onChange(of: run.steps.count) { _, _ in
                        if let last = run.steps.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
            }
        }
    }
}

struct HistoryRunView: View {
    let record: AgentRunRecord

    var logURL: URL { Log.shared.agentRunsDirectory.appendingPathComponent("\(record.id).jsonl") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    RunStatusIcon(status: record.status)
                    Text(RunTitle.of(record)).font(.headline)
                    Spacer()
                    if FileManager.default.fileExists(atPath: logURL.path) {
                        Button("Открыть лог") { NSWorkspace.shared.activateFileViewerSelecting([logURL]) }
                    }
                }
                LabeledContent("Профиль", value: record.profile)
                LabeledContent("Запуск", value: record.trigger)
                if let c = record.exitCode { LabeledContent("Код выхода", value: "\(c)") }
                if let d = record.duration { LabeledContent("Длительность", value: "\(Int(d)) с") }
                if let e = record.error { Text(e).foregroundStyle(.red).textSelection(.enabled) }
                Text("Команда").font(.subheadline.weight(.semibold))
                Text(record.command).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Text("Последние шаги").font(.subheadline.weight(.semibold))
                Text(record.logTail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                DisclosureGroup("Задание") {
                    Text(record.prompt).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct StepRow: View {
    let step: AgentStep
    @LocalState private var expanded = false

    var icon: (String, Color) {
        switch step.kind {
        case .info: ("info.circle", .secondary)
        case .text: ("text.bubble", .primary)
        case .thinking: ("brain", .secondary)
        case .toolCall: ("hammer", .blue)
        case .toolResult: (step.isError ? "exclamationmark.triangle" : "arrow.turn.down.right", step.isError ? .red : .secondary)
        case .permission: ("hand.raised", .orange)
        case .error: ("xmark.octagon", .red)
        case .result: (step.isError ? "xmark.circle" : "checkmark.circle", step.isError ? .red : .green)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon.0).foregroundStyle(icon.1).frame(width: 16)
                Text(step.title)
                    .font(step.kind == .toolCall ? .system(.body, design: .monospaced) : .body)
                    .foregroundStyle(step.kind == .thinking ? .secondary : .primary)
                    .lineLimit(expanded ? nil : 3)
                Spacer()
                Text(step.time.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.tertiary)
            }
            if expanded, !step.detail.isEmpty, step.detail != step.title {
                Text(step.detail)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { expanded.toggle() }
    }
}

struct PermissionCard: View {
    @EnvironmentObject var runner: AgentRunner
    let request: PermissionRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text("Агент просит разрешение").font(.headline)
                Spacer()
                Text(request.deadline, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("После этого — отказ")
            }
            Text(request.tool).font(.system(.body, design: .monospaced).weight(.semibold))
            if let a = request.argument {
                Text(a).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(6)
            } else {
                Text(request.input.encodedString(pretty: true)).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).lineLimit(10)
            }
            HStack {
                Button("Разрешить раз") { runner.broker.answer(request.id, .allowOnce) }
                    .keyboardShortcut(.defaultAction)
                Button("Всегда разрешать «\(request.suggestedRule)»") { runner.broker.answer(request.id, .allowAlways) }
                Spacer()
                Button("Запретить", role: .destructive) { runner.broker.answer(request.id, .deny) }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .padding(10)
    }
}

// MARK: - Entry points in the main window

struct SyncMenu: View {
    @EnvironmentObject var runner: AgentRunner

    var body: some View {
        Menu {
            Button("Все источники") { runner.sync() }
            Divider()
            Button("YouTrack") { runner.sync(.youtrack) }
            Button("Slack") { runner.sync(.slack) }
            Button("Google Docs / Sheets") { runner.sync(.gdoc) }
            Divider()
            Button("Закрыть в источниках сейчас") {
                try? runner.store.releaseDeferredOutbox()
                runner.enqueueOutboxRun()
            }
        } label: {
            Label("Синхронизировать", systemImage: "arrow.triangle.2.circlepath")
        }
        .help("Запустить агента")
        .disabled(runner.profile == nil)
    }
}

struct AgentStatusButton: View {
    @EnvironmentObject var runner: AgentRunner
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "agent") } label: {
            if runner.isWaitingForPermission {
                Label("Агент ждёт ответа", systemImage: "hand.raised.fill").foregroundStyle(.orange)
            } else if runner.isBusy {
                Label("Агент работает", systemImage: "sparkles").symbolEffect(.pulse)
            } else {
                Label("Агент", systemImage: "sparkles")
            }
        }
        .help(runner.isWaitingForPermission ? "Агент ждёт ответа" : runner.isBusy ? "Агент работает" : "Окно агента")
    }
}

struct AgentTaskSection: View {
    @EnvironmentObject var runner: AgentRunner
    let task: TaskItem

    var body: some View {
        Section("Агент") {
            Button {
                runner.assign(task)
            } label: {
                Label("Поручить агенту", systemImage: "sparkles")
            }
            .disabled(runner.profile == nil || runner.queue.contains { $0.taskIDs.contains(task.id) })
            if let c = runner.current, c.request.taskIDs.contains(task.id) {
                Label("Агент работает над задачей", systemImage: "hourglass").foregroundStyle(.secondary)
            }
        }
    }
}

struct AgentMenuItems: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var runner: AgentRunner
    let ids: [String]

    var body: some View {
        Divider()
        Button("Поручить агенту") {
            for id in ids { if let t = model.task(id) { runner.assign(t) } }
        }
        .disabled(runner.profile == nil)
    }
}

// MARK: - Settings

struct AgentSettings: View {
    @EnvironmentObject var runner: AgentRunner
    @EnvironmentObject var scheduler: SyncScheduler
    @AppStorage("youtrackBaseURL") private var youtrackBase = ""
    @LocalState private var editing: HarnessProfile?
    @LocalState private var tick = 0

    var profiles: [HarnessProfile] { _ = tick; return runner.profiles.all() }

    var body: some View {
        Form {
            Section {
                Picker("Профиль по умолчанию", selection: $runner.defaultProfileID) {
                    ForEach(profiles) { Text($0.name).tag($0.id) }
                }
                Toggle("Запускать агента после действий в списке", isOn: $runner.autoProcessOutbox)
                Text("Закрытие задачи со ссылкой ставит «закрыть в источнике»; агент запускается через ~30 с, пока работает «Отменить».")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Синхронизация по расписанию") {
                ForEach(SyncScheduler.sources, id: \.0) { s, title in
                    HStack {
                        Picker(title, selection: Binding(get: { scheduler.interval(s) }, set: { scheduler.setInterval(s, minutes: $0) })) {
                            ForEach(SyncScheduler.choices, id: \.self) { m in
                                Text(m == 0 ? "выкл" : m < 60 ? "каждые \(m) мин" : "каждые \(m / 60) ч").tag(m)
                            }
                        }
                        if let d = scheduler.lastRun(s) {
                            Text(d.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Каждый запуск тратит токены. Задания: integrations/sync-*.md.").font(.caption).foregroundStyle(.secondary)
                TextField("Адрес YouTrack", text: $youtrackBase, prompt: Text("https://company.youtrack.cloud"))
            }
            if let p = editing {
                ProfileEditor(profile: p) { saved in
                    runner.profiles.save(saved)
                    editing = saved
                    tick += 1
                } onRevoke: { rule in
                    runner.profiles.revoke(profile: p.id, rule: rule)
                    editing = runner.profiles.get(p.id)
                    tick += 1
                }
            }
            Section("Профили") {
                ForEach(profiles) { p in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(p.name)
                            Text("\(p.kind.title) · \(p.command)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Изменить") { editing = p }
                    }
                }
                Button("Добавить профиль") {
                    let p = HarnessProfile(name: "Новый профиль", kind: .custom, command: "", allowedTools: [])
                    runner.profiles.save(p)
                    editing = p
                    tick += 1
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct ProfileEditor: View {
    @LocalState var profile: HarnessProfile
    let onSave: (HarnessProfile) -> Void
    let onRevoke: (String) -> Void
    @LocalState private var newRule = ""

    init(profile: HarnessProfile, onSave: @escaping (HarnessProfile) -> Void, onRevoke: @escaping (String) -> Void) {
        _profile = LocalState(initialValue: profile)
        self.onSave = onSave
        self.onRevoke = onRevoke
    }

    var body: some View {
        Section("Профиль «\(profile.name)»") {
            TextField("Название", text: $profile.name)
            Picker("Тип", selection: $profile.kind) {
                ForEach(HarnessKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField("Команда", text: $profile.command, prompt: Text("claude / opencode acp / путь"))
            TextField("Рабочий каталог", text: $profile.workingDirectory, prompt: Text("пусто — отдельная пустая папка"))
            if profile.kind == .claudeCode { TextField("Модель", text: $profile.model, prompt: Text("по умолчанию")) }
            Stepper("Таймаут запуска: \(profile.timeoutMinutes) мин", value: $profile.timeoutMinutes, in: 1...120)
            Stepper("Ждать ответа о разрешении: \(profile.permissionTimeoutSeconds) с", value: $profile.permissionTimeoutSeconds, in: 15...1800, step: 15)
            Button("Сохранить") { onSave(profile) }
        }
        Section("Разрешено без вопросов") {
            ForEach(profile.allowedTools, id: \.self) { rule in
                HStack {
                    Text(rule).font(.system(.body, design: .monospaced))
                    Spacer()
                    Button("Отозвать", role: .destructive) {
                        profile.allowedTools.removeAll { $0 == rule }
                        onRevoke(rule)
                    }
                    .buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Правило", text: $newRule, prompt: Text("mcp__youtrack__get_issue, Bash(git status)"))
                Button("Добавить") {
                    let r = newRule.trimmingCharacters(in: .whitespaces)
                    guard !r.isEmpty, !profile.allowedTools.contains(r) else { return }
                    profile.allowedTools.append(r)
                    onSave(profile)
                    newRule = ""
                }
            }
            if profile.kind == .custom {
                Text("Произвольная команда не спрашивает разрешений: используются только её собственные настройки.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct SourceMenu: View {
    @EnvironmentObject var runner: AgentRunner
    let source: LinkSource

    var body: some View {
        Button("Синхронизировать \(source.title)") { runner.sync(source) }
            .disabled(![.youtrack, .slack, .gdoc, .gsheet].contains(source))
    }
}

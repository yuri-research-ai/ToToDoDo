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
                    Section("Now") { RunRow(record: c.record, live: true).tag(c.id) }
                }
                if !runner.queue.isEmpty {
                    Section("Queue") {
                        ForEach(runner.queue) { q in
                            HStack {
                                Image(systemName: "clock").foregroundStyle(.secondary)
                                Text(q.title).lineLimit(1).sFont(.body)
                                Spacer()
                                Button { runner.cancelQueued(q.id) } label: { Image(systemName: "xmark.circle") }
                                    .buttonStyle(.borderless).help("Remove from queue")
                            }
                        }
                    }
                }
                Section("History") {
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
                    ContentUnavailableView("The agent is not running", systemImage: "sparkles",
                                           description: Text("Write a prompt below, or start runs from Sync, Delegate to Agent and actions in the list."))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PromptComposer { selected = nil }
            }
        }
        .toolbar {
            ToolbarItemGroup {
                SyncMenu()
                if runner.isBusy {
                    Button(role: .destructive) { runner.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                }
            }
        }
        .navigationTitle("Agent")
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
                Text(RunTitle.of(record)).lineLimit(1).sFont(.body)
                Text("\(record.profile) · \(record.createdAt.formatted(date: .abbreviated, time: .shortened))\(record.duration.map { " · \(Int($0)) s" } ?? "")")
                    .sFont(.caption).foregroundStyle(.secondary)
                if let e = record.error, !live { Text(e).sFont(.caption).foregroundStyle(.red).lineLimit(2) }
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
        case "outbox": return "Close in sources"
        case "assign": return "Delegated task"
        case "prompt": return "Prompt"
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
                Text(RunTitle.of(run.record)).sFont(.headline)
                Spacer()
                Button("Log") { NSWorkspace.shared.activateFileViewerSelecting([run.logURL]) }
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
                    Text(RunTitle.of(record)).sFont(.headline)
                    Spacer()
                    if FileManager.default.fileExists(atPath: logURL.path) {
                        Button("Open Log") { NSWorkspace.shared.activateFileViewerSelecting([logURL]) }
                    }
                }
                LabeledContent("Profile", value: record.profile)
                LabeledContent("Trigger", value: record.trigger)
                if let c = record.exitCode { LabeledContent("Exit code", value: "\(c)") }
                if let d = record.duration { LabeledContent("Duration", value: "\(Int(d)) s") }
                if let e = record.error { Text(e).foregroundStyle(.red).textSelection(.enabled) }
                Text("Command").sFont(.subheadline, weight: .semibold)
                Text(record.command).sFont(.caption, design: .monospaced).textSelection(.enabled)
                Text("Last steps").sFont(.subheadline, weight: .semibold)
                Text(record.logTail).sFont(.caption, design: .monospaced).textSelection(.enabled)
                DisclosureGroup("Prompt") {
                    Text(record.prompt).sFont(.caption, design: .monospaced).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .sFont(.callout)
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
                    .sFont(step.kind == .toolCall ? .caption : .callout, design: step.kind == .toolCall ? .monospaced : .default)
                    .foregroundStyle(step.kind == .thinking ? .secondary : .primary)
                    .lineLimit(expanded ? nil : 3)
                Spacer()
                Text(step.time.formatted(date: .omitted, time: .standard)).sFont(.caption2).foregroundStyle(.tertiary)
            }
            if expanded, !step.detail.isEmpty, step.detail != step.title {
                Text(step.detail)
                    .sFont(.caption, design: .monospaced)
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
                Text("The agent asks for permission").sFont(.headline)
                Spacer()
                Text(request.deadline, style: .timer).sFont(.caption, monospacedDigit: true).foregroundStyle(.secondary)
                    .help("Denied after that")
            }
            Text(request.tool).sFont(.callout, weight: .semibold, design: .monospaced)
            if let a = request.argument {
                Text(a).sFont(.callout, design: .monospaced).textSelection(.enabled).lineLimit(6)
            } else {
                Text(request.input.encodedString(pretty: true)).sFont(.caption, design: .monospaced)
                    .textSelection(.enabled).lineLimit(10)
            }
            HStack {
                Button("Allow Once") { runner.broker.answer(request.id, .allowOnce) }
                    .keyboardShortcut(.defaultAction)
                Button("Always allow “\(request.suggestedRule)”") { runner.broker.answer(request.id, .allowAlways) }
                Spacer()
                Button("Deny", role: .destructive) { runner.broker.answer(request.id, .deny) }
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
    @ObservedObject private var catalog: McpCatalog = AppEnvironment.shared.runner.catalog

    var body: some View {
        Menu {
            Button("All sources") { runner.sync() }
                .disabled(catalog.connected.isEmpty)
            Divider()
            ForEach(catalog.connected) { s in
                Button(s.name) { runner.syncServer(s.name) }
            }
            Button(catalog.refreshing ? "Refreshing server list…" : "Refresh server list") { catalog.refresh(profile: runner.profile) }
                .disabled(catalog.refreshing)
            Divider()
            Button("Close in sources now") {
                try? runner.store.releaseDeferredOutbox()
                runner.enqueueOutboxRun()
            }
        } label: {
            Label("Sync", systemImage: "arrow.triangle.2.circlepath")
        }
        .help("Run the agent")
        .disabled(runner.profile == nil)
    }
}

struct AgentStatusButton: View {
    @EnvironmentObject var runner: AgentRunner
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "agent") } label: {
            if runner.isWaitingForPermission {
                Label("Agent is waiting for you", systemImage: "hand.raised.fill").foregroundStyle(.orange)
            } else if runner.isBusy {
                Label("Agent is working", systemImage: "sparkles").symbolEffect(.pulse)
            } else {
                Label("Agent", systemImage: "sparkles")
            }
        }
        .help(runner.isWaitingForPermission ? "Agent is waiting for you" : runner.isBusy ? "Agent is working" : "Agent window")
    }
}

/// Free-form prompt at the bottom of the Agent window.
struct PromptComposer: View {
    @EnvironmentObject var runner: AgentRunner
    /// Called after a run is queued (e.g. to show the live run).
    var onStart: () -> Void = {}
    @LocalState private var prompt = ""
    @LocalState private var workdir: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $prompt)
                    .sFont(.body)
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                if prompt.isEmpty {
                    Text("Ask the agent anything — it has your task list (totododo) and your MCP servers…")
                        .sFont(.body).foregroundStyle(.tertiary)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 60, maxHeight: 160)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                WorkdirPicker(path: $workdir, defaultLabel: "Profile folder: \(WorkdirPicker.label(runner.profile?.workingDirectory ?? ""))")
                    .frame(maxWidth: 280)
                if let p = runner.profile { Text(p.name).sFont(.caption).foregroundStyle(.secondary) }
                Spacer()
                if runner.isBusy { Text("Queued after the current run").sFont(.caption).foregroundStyle(.secondary) }
                Button("Run") { run() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(runner.profile == nil || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("⌘↩")
            }
        }
        .padding(10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    func run() {
        if let workdir { RecentWorkdirs.add(workdir) }
        guard runner.runPrompt(prompt, workingDirectory: workdir) != nil else { return }
        Log.shared.info(.ui, "agent prompt", ["chars": .int(prompt.count)])
        prompt = ""
        onStart()
    }
}

struct AgentTaskSection: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var runner: AgentRunner
    let task: TaskItem

    var body: some View {
        Section("Agent") {
            Button {
                model.delegateIDs = [task.id]
            } label: {
                Label("Delegate to Agent", systemImage: "sparkles")
            }
            .disabled(runner.profile == nil || runner.queue.contains { $0.taskIDs.contains(task.id) })
            if let c = runner.current, c.request.taskIDs.contains(task.id) {
                Label("The agent is working on this task", systemImage: "hourglass").foregroundStyle(.secondary)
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
        Button("Delegate to Agent…") { model.delegateIDs = ids }
            .disabled(runner.profile == nil)
    }
}

/// Prompt for a delegated task: the user says what the agent should do.
struct DelegateSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var runner: AgentRunner
    @Environment(\.dismiss) private var dismiss
    let ids: [String]
    @LocalState private var prompt = ""
    /// nil: the profile's working directory.
    @LocalState private var workdir: String?
    @FocusState private var focused: Bool

    var tasks: [TaskItem] { ids.compactMap { model.task($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tasks.count == 1 ? "Delegate to Agent" : "Delegate \(tasks.count) tasks to Agent").sFont(.headline)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(tasks.prefix(5)) { t in
                    Label(t.title, systemImage: "circle").sFont(.callout).lineLimit(1).foregroundStyle(.secondary)
                }
                if tasks.count > 5 { Text("and \(tasks.count - 5) more").sFont(.caption).foregroundStyle(.secondary) }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $prompt)
                    .sFont(.body)
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                if prompt.isEmpty {
                    Text("What should the agent do? Leave empty to let it work from the task itself.")
                        .sFont(.body).foregroundStyle(.tertiary)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 120)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                if let p = runner.profile { Text(p.name).sFont(.caption).foregroundStyle(.secondary) }
                WorkdirPicker(path: $workdir, defaultLabel: "Profile folder: \(WorkdirPicker.label(runner.profile?.workingDirectory ?? ""))")
                    .frame(maxWidth: 260)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Delegate") { delegate() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(runner.profile == nil || tasks.isEmpty)
            }
            Text("⌘↩ to delegate").sFont(.caption2).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 480)
        .onAppear { focused = true }
    }

    func delegate() {
        if let workdir { RecentWorkdirs.add(workdir) }
        for t in tasks { runner.assign(t, instructions: prompt, workingDirectory: workdir) }
        Log.shared.info(.ui, "delegate", ["tasks": .int(tasks.count), "prompt": .bool(!prompt.isEmpty)])
        dismiss()
    }
}

// MARK: - Settings

struct AgentSettings: View {
    @EnvironmentObject var runner: AgentRunner
    @ObservedObject private var catalog: McpCatalog = AppEnvironment.shared.runner.catalog
    @EnvironmentObject var scheduler: SyncScheduler
    @AppStorage("youtrackBaseURL") private var youtrackBase = ""
    @LocalState private var editing: HarnessProfile?
    @LocalState private var tick = 0

    var profiles: [HarnessProfile] { _ = tick; return runner.profiles.all() }

    var body: some View {
        Form {
            Section {
                Picker("Default profile", selection: $runner.defaultProfileID) {
                    ForEach(profiles) { Text($0.name).tag($0.id) }
                }
                Toggle("Run the agent after actions in the list", isOn: $runner.autoProcessOutbox)
                Text("Closing a linked task queues “close in source”; the agent starts after ~30 s, while Undo still works.")
                    .sFont(.caption).foregroundStyle(.secondary)
            }
            Section("Scheduled sync") {
                ForEach(runner.catalog.servers) { s in
                    HStack {
                        Picker(s.name, selection: Binding(get: { scheduler.interval(s.name) }, set: { scheduler.setInterval(s.name, minutes: $0) })) {
                            ForEach(SyncScheduler.choices, id: \.self) { m in
                                Text(m == 0 ? "off" : m < 60 ? "every \(m) min" : "every \(m / 60) h").tag(m)
                            }
                        }
                        .disabled(!s.status.usable)
                        if let d = runner.lastSync(s.name) {
                            Text(d.formatted(.relative(presentation: .named))).sFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Button(runner.catalog.refreshing ? "Refreshing…" : "Refresh server list") { runner.catalog.refresh(profile: runner.profile) }
                        .disabled(runner.catalog.refreshing)
                    if let e = runner.catalog.error { Text(e).sFont(.caption).foregroundStyle(.red) }
                }
                Text("Every run costs tokens. Prompts: integrations/sync-*.md.").sFont(.caption).foregroundStyle(.secondary)
                TextField("YouTrack address", text: $youtrackBase, prompt: Text("https://company.youtrack.cloud"))
            }
            if let p = editing {
                ProfileEditor(profile: p) { saved in
                    runner.profiles.save(saved)
                    editing = saved
                    tick += 1
                    if saved.id == runner.profile?.id { runner.catalog.refresh(profile: saved) }
                } onRevoke: { rule in
                    runner.profiles.revoke(profile: p.id, rule: rule)
                    editing = runner.profiles.get(p.id)
                    tick += 1
                }
            }
            Section("Profiles") {
                ForEach(profiles) { p in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(p.name)
                            Text("\(p.kind.title) · \(p.command)").sFont(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Change") { editing = p }
                    }
                }
                Button("Add Profile") {
                    let p = HarnessProfile(name: "New profile", kind: .custom, command: "", allowedTools: [])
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

    var approvalHelp: String {
        switch profile.approval {
        case .ask: "Every call outside the allowed list below is asked."
        case .autoReads: "Reads run without asking: MCP get/list/search/read tools, file reads, read-only shell (ls, grep, git log…). Writes, other commands and anything touching secrets (.env, keys, credentials) are asked."
        case .claudeAuto: "Claude Code's auto mode decides what is safe, as in your console. Fewest questions; the agent may change files and run commands without asking."
        }
    }

    var body: some View {
        Section("Profile “\(profile.name)”") {
            TextField("Title", text: $profile.name)
            Picker("Kind", selection: $profile.kind) {
                ForEach(HarnessKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField("Command", text: $profile.command, prompt: Text("claude / opencode acp / path"))
            LabeledContent("Working directory") {
                HStack {
                    TextField("", text: $profile.workingDirectory, prompt: Text("empty — \(AgentFolder.displayPath)")).labelsHidden()
                    Button("Choose…") {
                        if let p = RecentWorkdirs.choose(startingAt: profile.workingDirectory) { profile.workingDirectory = p }
                    }
                }
            }
            HStack {
                Text("Empty: \(AgentFolder.displayPath). Its CLAUDE.md applies to every run, and Always allow rules are saved in its .claude/settings.local.json, so they also work when you run claude there. MCP servers added with local/project scope load only in their own folder.")
                    .sFont(.caption).foregroundStyle(.secondary)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([AgentFolder.resolve(profile.workingDirectory)])
                }
                .buttonStyle(.link).sFont(.caption)
            }
                .sFont(.caption).foregroundStyle(.secondary)
            if profile.kind == .claudeCode { TextField("Model", text: $profile.model, prompt: Text("default")) }
            Picker("Approvals", selection: $profile.approval) {
                ForEach(ApprovalMode.allCases, id: \.self) { m in
                    if m != .claudeAuto || profile.kind == .claudeCode { Text(m.title).tag(m) }
                }
            }
            Text(approvalHelp).sFont(.caption).foregroundStyle(.secondary)
            Stepper("Run timeout: \(profile.timeoutMinutes) min", value: $profile.timeoutMinutes, in: 1...120)
            Stepper("Wait for a permission answer: \(profile.permissionTimeoutSeconds) s", value: $profile.permissionTimeoutSeconds, in: 15...1800, step: 15)
            Button("Save") { onSave(profile) }
        }
        Section("Allowed without asking") {
            ForEach(profile.allowedTools, id: \.self) { rule in
                HStack {
                    Text(rule).sFont(.body, design: .monospaced)
                    Spacer()
                    Button("Revoke", role: .destructive) {
                        profile.allowedTools.removeAll { $0 == rule }
                        onRevoke(rule)
                    }
                    .buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Rule", text: $newRule, prompt: Text("mcp__youtrack__get_issue, Bash(git status)"))
                Button("Add") {
                    let r = newRule.trimmingCharacters(in: .whitespaces)
                    guard !r.isEmpty, !profile.allowedTools.contains(r) else { return }
                    profile.allowedTools.append(r)
                    onSave(profile)
                    newRule = ""
                }
            }
            if profile.kind == .custom {
                Text("A custom command never asks for permissions: only its own settings apply.")
                    .sFont(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Sidebar "Sources": every MCP server the agent can use.
struct ServersSection: View {
    @EnvironmentObject var runner: AgentRunner
    @ObservedObject private var catalog: McpCatalog = AppEnvironment.shared.runner.catalog

    var body: some View {
        Section {
            ForEach(catalog.servers) { s in
                SidebarRow(item: .server(s.name), subtitle: subtitle(s))
                    .opacity(s.status.usable ? 1 : 0.55)
                    .contextMenu {
                        Button("Sync \(s.name)") { runner.syncServer(s.name) }.disabled(!s.status.usable)
                        Button("Refresh server list") { catalog.refresh(profile: runner.profile) }
                    }
            }
            if catalog.servers.isEmpty {
                Button(catalog.refreshing ? "Looking for MCP servers…" : "Find MCP servers") { catalog.refresh(profile: runner.profile) }
                    .buttonStyle(.link)
                    .disabled(catalog.refreshing)
            }
        } header: {
            HStack {
                Text("Sources")
                Spacer()
                if catalog.refreshing { ProgressView().controlSize(.mini) }
            }
        }
    }

    func subtitle(_ s: McpServerEntry) -> String? {
        switch s.status {
        case .needsAuth: return "needs authentication"
        case .failed: return "not connected"
        case .unknown: return nil
        case .connected, .notChecked:
            guard let d = runner.lastSync(s.name) else { return "never synced" }
            return "synced \(d.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))"
        }
    }
}

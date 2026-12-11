import AgentRunner
import AppKit
import Core
import MCPServer
import SwiftUI

/// Long-lived objects, created once before any scene.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let store: TaskStore
    let model: AppModel
    let updates: UpdateController
    let mcp: MCPServer?
    let mcpError: String?
    let profiles: ProfileStore
    let runner: AgentRunner
    let scheduler: SyncScheduler
    /// Tasks added by agents since the last notification, by agent name.
    private var agentAdded: [String: Int] = [:]
    private var agentAddedTimer: Timer?

    private init() {
        Log.shared.level = LogLevel(name: UserDefaults.standard.string(forKey: "logLevel") ?? "debug") ?? .debug
        let store: TaskStore
        do {
            try AppPaths.ensureDataDirectory()
            store = try TaskStore(path: AppPaths.databaseURL.path)
        } catch {
            Log.shared.error(.db, "cannot open database, using in-memory store", ["error": .string("\(error)")])
            store = try! TaskStore.inMemory()
        }
        try? store.failInterruptedRuns()
        try? store.requeueStaleClaims(olderThan: 30 * 60)
        self.store = store
        model = AppModel(store: store)
        updates = UpdateController()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        profiles = ProfileStore(url: AppPaths.dataDirectory.appendingPathComponent("profiles.json"))
        runner = AgentRunner(store: store, profiles: profiles,
                             bridgeExecutable: Bundle.main.executablePath ?? CommandLine.arguments[0])
        scheduler = SyncScheduler(runner: runner)
        do {
            let token = try MCPToken.loadOrCreate(at: AppPaths.tokenURL)
            let server = MCPServer(store: store, token: token, version: version)
            let saved = UserDefaults.standard.integer(forKey: "mcpPort")
            let port = try server.start(port: saved > 0 ? UInt16(saved) : MCPServer.defaultPort)
            try ServerInfo.write(ServerInfo(port: port, pid: ProcessInfo.processInfo.processIdentifier), to: AppPaths.serverInfoURL)
            server.register(runner.broker.claudePermissionTool())
            mcp = server
            mcpError = nil
        } catch {
            Log.shared.error(.mcp, "server failed to start", ["error": .string("\(error)")])
            mcp = nil
            mcpError = "\(error)"
        }
        wire()
    }

    private func wire() {
        let runner = runner
        let model = model
        model.onOutboxChanged = { runner.outboxChanged() }
        model.onProcessMaterial = { runner.processMaterial($0) }
        updates.isAgentBusy = { runner.isBusy || runner.isWaitingForPermission }
        // Pending outbox from a previous session.
        runner.outboxChanged()
        scheduler.start()
        AgentFolder.ensureDefault()
        if !UserDefaults.standard.bool(forKey: "agentFolderRulesSynced") {
            profiles.syncFolderRules()
            UserDefaults.standard.set(true, forKey: "agentFolderRulesSynced")
        }
        runner.catalog.refresh(profile: runner.profile)

        let n = Notifier.shared
        n.setUp()
        n.onPermissionAnswer = { id, d in runner.broker.answer(id, d, by: "notification") }
        n.onTaskDone = { id in
            if model.task(id)?.isOpen == true { model.toggleDone(id) }
        }
        n.onTaskSnooze = { id in
            let d = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))
            model.update(id, TaskPatch(today: false, dueAt: .some(d)), op: "snooze")
        }
        n.onOpen = { what in
            NSApp.activate(ignoringOtherApps: true)
            if let what, model.task(what) != nil {
                model.selection = [what]
                OpenWindow.open("main")
            } else {
                OpenWindow.open(what == "agent" ? "agent" : "main")
            }
        }
        runner.onPermissionRequest = { req in
            // The card in the Agent window is enough when that window is in front.
            let agentInFront = NSApp.isActive && NSApp.keyWindow?.title == "Agent"
            if !agentInFront {
                n.post(id: "perm-\(req.id)", title: "The agent asks for permission", body: req.tool + (req.argument.map { "\n\($0)" } ?? ""),
                       category: .permission, info: ["permission": req.id], sound: true)
            }
        }
        runner.onRunFinished = { rec in
            n.remove(ids: [])
            if rec.status == .failed || rec.status == .timedOut {
                n.post(id: "run-\(rec.id)", title: "Agent failed", body: "\(RunTitle.of(rec)): \(rec.error ?? rec.status.rawValue)",
                       category: .agentFailed, info: ["window": "agent"])
            }
            let failedOutbox = (try? model.store.outbox(states: [.failed]))?.filter { $0.traceID == rec.traceID || $0.claimedBy == rec.profile } ?? []
            if !failedOutbox.isEmpty, rec.trigger == "outbox" {
                n.post(id: "outbox-\(rec.id)", title: "Could not close in source", body: "\(failedOutbox.count) — open the task to retry",
                       category: .agentFailed, info: ["task": failedOutbox[0].taskID])
            }
        }
        mcp?.onToolCall = { [weak self] tool, ctx, result in
            guard tool == "upsert_task", result?["created"]?.bool == true else { return }
            Task { @MainActor in self?.noteAgentAdded(ctx.agent) }
        }
    }

    private func noteAgentAdded(_ agent: String) {
        agentAdded[agent, default: 0] += 1
        agentAddedTimer?.invalidate()
        agentAddedTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                for (agent, count) in self.agentAdded {
                    Notifier.shared.post(id: "added-\(ULID.make())", title: "\(agent) added \(count) tasks", body: "They are in the Inbox.",
                                         category: .info, info: ["window": "main"])
                }
                self.agentAdded = [:]
            }
        }
    }
}

struct ToToDoDoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppEnvironment.shared.model
    @StateObject private var updates = AppEnvironment.shared.updates
    @StateObject private var runner = AppEnvironment.shared.runner
    @StateObject private var scheduler = AppEnvironment.shared.scheduler

    var body: some Scene {
        Window("ToToDoDo", id: "main") {
            MainView()
                .environmentObject(model)
                .environmentObject(updates)
                .environmentObject(runner)
                .frame(minWidth: 760, minHeight: 480)
                .background(OpenWindow())
                .uiScaled()
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            AppCommands(model: model)
            TextSizeCommands()
        }

        Window("Connect AI", id: "connect") {
            ConnectAIView()
                .uiScaled()
        }
        .defaultSize(width: 640, height: 640)

        Window("Agent", id: "agent") {
            AgentWindow()
                .environmentObject(model)
                .environmentObject(runner)
                .uiScaled()
        }
        .defaultSize(width: 980, height: 640)

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
                .environmentObject(updates)
                .environmentObject(runner)
                .uiScaled()
        } label: {
            MenuBarLabel(model: model, runner: runner, updates: updates)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(updates)
                .environmentObject(runner)
                .environmentObject(scheduler)
                .uiScaled()
        }
    }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                // A focused text field keeps its own undo.
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                } else {
                    model.undo()
                }
            }
            .keyboardShortcut("z")
            Button("Retry") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .appSettings) {
            OpenWindowButton(title: "Connect AI…", id: "connect")
        }
        CommandGroup(after: .newItem) {
            Button("New Task") { NotificationCenter.default.post(name: .focusNewTask, object: nil) }
                .keyboardShortcut("n")
        }
        CommandMenu("Tasks") {
            Button("Command Palette") { model.showPalette = true }
                .keyboardShortcut("k")
            Divider()
            Button("Done / Reopen") { model.toggleDoneSelected() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.selection.isEmpty)
            Button("Today") { model.toggleTodaySelected() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty)
            Divider()
            ForEach(0..<4) { p in
                Button("Priority P\(p)") { model.setPriority(p) }
                    .keyboardShortcut(KeyEquivalent(Character("\(p + 1)")), modifiers: .command)
                    .disabled(model.selection.isEmpty)
            }
            Divider()
            Button("List") { model.mode = .list }.keyboardShortcut("1", modifiers: [.command, .option])
            Button("Board") { model.mode = .board }.keyboardShortcut("2", modifiers: [.command, .option])
            Button("Calendar") { model.mode = .calendar }.keyboardShortcut("3", modifiers: [.command, .option])
        }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var runner: AgentRunner
    @ObservedObject var updates: UpdateController

    var body: some View {
        let n = model.count(.today)
        HStack(spacing: 2) {
            if runner.isWaitingForPermission {
                Image(systemName: "hand.raised.fill")
            } else if runner.isBusy {
                Image(systemName: "sparkles")
            } else if updates.readyVersion != nil {
                Image(systemName: "arrow.down.circle")
            } else {
                Image(systemName: "checklist")
            }
            if n > 0 { Text("\(n)") }
        }
    }
}

/// Lets non-view code open scenes by id.
struct OpenWindow: View {
    @Environment(\.openWindow) private var openWindow
    @MainActor static var handler: ((String) -> Void)?

    @MainActor static func open(_ id: String) { handler?(id) }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onAppear { OpenWindow.handler = { openWindow(id: $0) } }
    }
}

struct UpdateBanner: View {
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        if let v = updates.readyVersion {
            HStack {
                Image(systemName: "arrow.down.circle")
                Text("Update \(v) is ready")
                Spacer()
                Button("Restart") { updates.restartToUpdate() }
                    .buttonStyle(.borderless)
            }
            .sFont(.callout)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.blue.opacity(0.08))
        }
        if let v = updates.justUpdatedTo {
            HStack {
                Image(systemName: "checkmark.seal")
                Text("Updated to \(v)")
                Link("What's new", destination: UpdateController.changelogURL)
                Spacer()
                Button { updates.justUpdatedTo = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
            .sFont(.callout)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.green.opacity(0.08))
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updates: UpdateController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            UpdateBanner()
            MenuBarAgentStatus()
            VStack(alignment: .leading, spacing: 6) {
                Text("Today").sFont(.headline)
                let top = Array(model.items(for: .today).prefix(8))
                if top.isEmpty {
                    Text("Nothing for today").foregroundStyle(.secondary)
                }
                ForEach(top) { t in
                    HStack {
                        Button { model.toggleDone(t.id) } label: {
                            Image(systemName: t.isOpen ? "circle" : "checkmark.circle.fill")
                                .foregroundStyle(t.isOpen ? PriorityStyle.color(t.priority) : .green)
                        }
                        .buttonStyle(.plain)
                        Text(t.title).lineLimit(1)
                        Spacer()
                    }
                }
            }
            .padding(12)
            Divider()
            HStack {
                Button("Open ToToDoDo") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .padding(10)
        }
        .frame(width: 320)
    }
}

struct OpenWindowButton: View {
    let title: String
    let id: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(title) {
            openWindow(id: id)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct MenuBarAgentStatus: View {
    @EnvironmentObject var runner: AgentRunner
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if runner.isWaitingForPermission || runner.isBusy {
            Button {
                openWindow(id: "agent")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                HStack {
                    Image(systemName: runner.isWaitingForPermission ? "hand.raised.fill" : "sparkles")
                    Text(runner.isWaitingForPermission ? "Agent is waiting for you" : "Agent is working")
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background((runner.isWaitingForPermission ? Color.orange : Color.purple).opacity(0.12))
            }
            .buttonStyle(.plain)
        }
    }
}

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
        do {
            let token = try MCPToken.loadOrCreate(at: AppPaths.tokenURL)
            let server = MCPServer(store: store, token: token, version: version)
            let saved = UserDefaults.standard.integer(forKey: "mcpPort")
            let port = try server.start(port: saved > 0 ? UInt16(saved) : MCPServer.defaultPort)
            try ServerInfo.write(ServerInfo(port: port, pid: ProcessInfo.processInfo.processIdentifier), to: AppPaths.serverInfoURL)
            mcp = server
            mcpError = nil
        } catch {
            Log.shared.error(.mcp, "server failed to start", ["error": .string("\(error)")])
            mcp = nil
            mcpError = "\(error)"
        }
    }
}

struct ToToDoDoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppEnvironment.shared.model
    @StateObject private var updates = AppEnvironment.shared.updates

    var body: some Scene {
        Window("ToToDoDo", id: "main") {
            MainView()
                .environmentObject(model)
                .environmentObject(updates)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1100, height: 720)
        .commands { AppCommands(model: model) }

        Window("Подключить AI", id: "connect") {
            ConnectAIView()
        }
        .defaultSize(width: 640, height: 640)

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
                .environmentObject(updates)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(updates)
        }
    }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Отменить") {
                // A focused text field keeps its own undo.
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                } else {
                    model.undo()
                }
            }
            .keyboardShortcut("z")
            Button("Повторить") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .appSettings) {
            OpenWindowButton(title: "Подключить AI…", id: "connect")
        }
        CommandGroup(after: .newItem) {
            Button("Новая задача") { NotificationCenter.default.post(name: .focusNewTask, object: nil) }
                .keyboardShortcut("n")
        }
        CommandMenu("Задачи") {
            Button("Готово / вернуть") { model.toggleDoneSelected() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.selection.isEmpty)
            Button("Сегодня") { model.toggleTodaySelected() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty)
            Divider()
            ForEach(0..<4) { p in
                Button("Приоритет P\(p)") { model.setPriority(p) }
                    .keyboardShortcut(KeyEquivalent(Character("\(p + 1)")), modifiers: .command)
                    .disabled(model.selection.isEmpty)
            }
            Divider()
            Button("Список") { model.mode = .list }.keyboardShortcut("1", modifiers: [.command, .option])
            Button("Доска") { model.mode = .board }.keyboardShortcut("2", modifiers: [.command, .option])
        }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let n = model.count(.today)
        HStack(spacing: 2) {
            Image(systemName: "checklist")
            if n > 0 { Text("\(n)") }
        }
    }
}

struct UpdateBanner: View {
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        if let v = updates.readyVersion {
            HStack {
                Image(systemName: "arrow.down.circle")
                Text("Обновление \(v) готово")
                Spacer()
                Button("Перезапустить") { updates.restartToUpdate() }
                    .buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.blue.opacity(0.08))
        }
        if let v = updates.justUpdatedTo {
            HStack {
                Image(systemName: "checkmark.seal")
                Text("Обновлено до \(v)")
                Link("Что нового", destination: UpdateController.changelogURL)
                Spacer()
                Button { updates.justUpdatedTo = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
            .font(.callout)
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
            VStack(alignment: .leading, spacing: 6) {
                Text("Сегодня").font(.headline)
                let top = Array(model.items(for: .today).prefix(8))
                if top.isEmpty {
                    Text("На сегодня ничего").foregroundStyle(.secondary)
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
                Button("Открыть ToToDoDo") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }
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

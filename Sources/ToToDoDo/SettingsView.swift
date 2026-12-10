import AppKit
import Core
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("Основные", systemImage: "gearshape") }
            AgentSettings()
                .tabItem { Label("Агент", systemImage: "sparkles") }
            ConnectAIView()
                .tabItem { Label("Подключить AI", systemImage: "link") }
            UpdatesSettings()
                .tabItem { Label("Обновления", systemImage: "arrow.triangle.2.circlepath") }
            DiagnosticsSettings()
                .tabItem { Label("Диагностика", systemImage: "stethoscope") }
        }
        .frame(width: 620, height: 560)
        .padding()
    }
}

struct UpdatesSettings: View {
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        Form {
            LabeledContent("Текущая версия", value: updates.currentVersion)
            if updates.isAvailable {
                Toggle("Обновлять автоматически", isOn: Binding(
                    get: { updates.automaticallyUpdates },
                    set: { updates.automaticallyUpdates = $0 }
                ))
                HStack {
                    Button("Проверить сейчас") { updates.checkNow() }
                    if let d = updates.lastCheck {
                        Text("Проверено \(d.formatted(.relative(presentation: .named)))")
                            .foregroundStyle(.secondary)
                    }
                }
                if let v = updates.readyVersion {
                    HStack {
                        Text("Готово обновление \(v)")
                        Button("Перезапустить") { updates.restartToUpdate() }
                    }
                }
                if let e = updates.lastError {
                    Text(e).foregroundStyle(.secondary).font(.caption)
                }
            } else {
                Text("Обновления работают только в собранном приложении.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct DiagnosticsSettings: View {
    @AppStorage("logLevel") private var logLevel = "debug"

    var body: some View {
        Form {
            Picker("Уровень логов", selection: $logLevel) {
                Text("debug").tag("debug")
                Text("info").tag("info")
            }
            .onChange(of: logLevel) { _, new in
                Log.shared.level = LogLevel(name: new) ?? .debug
                Log.shared.info(.lifecycle, "log level changed", ["level": .string(new)])
            }
            HStack {
                Button("Открыть папку логов") {
                    try? FileManager.default.createDirectory(at: Log.shared.directory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(Log.shared.directory)
                }
                Button("Скопировать диагностику") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Diagnostics.report(), forType: .string)
                }
            }
        }
        .formStyle(.grouped)
    }
}

enum Diagnostics {
    /// Version, OS, paths and the tail of app.jsonl. The token is never included;
    /// the logger already masks it in every line.
    static func report() -> String {
        Log.shared.flush()
        let info = ProcessInfo.processInfo
        var out = """
        ToToDoDo \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
        macOS \(info.operatingSystemVersionString)
        data: \(AppPaths.dataDirectory.path)
        logs: \(Log.shared.directory.path)

        --- app.jsonl (tail) ---

        """
        if let data = try? Data(contentsOf: Log.shared.fileURL) {
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(200)
            out += lines.joined(separator: "\n")
        }
        return out
    }
}

struct GeneralSettings: View {
    @AppStorage("remindersEnabled") private var reminders = true
    @AppStorage("digestEnabled") private var digest = true
    @AppStorage("reminderHour") private var hour = 9
    @AppStorage("hideDockWhenClosed") private var hideDock = true
    @LocalState private var combo = HotKeyCombo.saved
    @LocalState private var recording = false
    @LocalState private var loginItem = LoginItem.isEnabled
    @LocalState private var loginError: String?
    @LocalState private var monitor: Any?

    var body: some View {
        Form {
            Section("Быстрый ввод") {
                LabeledContent("Сочетание клавиш") {
                    HStack {
                        Text(recording ? "Нажмите сочетание…" : combo.display)
                            .font(.system(.body, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                        Button(recording ? "Отмена" : "Изменить") { recording ? stopRecording() : startRecording() }
                        Button("По умолчанию") { apply(.default) }.disabled(combo == .default)
                    }
                }
                Text("Открывает панель поверх любого приложения: текст и токены !1, #тег, @сегодня, @завтра, ссылки.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Уведомления") {
                Toggle("Напоминать о сроках", isOn: $reminders)
                Toggle("Утренний дайджест", isOn: $digest)
                Stepper("Время: \(hour):00", value: $hour, in: 5...12)
            }
            .onChange(of: reminders) { _, _ in resched() }
            .onChange(of: digest) { _, _ in resched() }
            .onChange(of: hour) { _, _ in resched() }
            Section("Система") {
                Toggle("Запускать при входе в систему", isOn: Binding(get: { loginItem }, set: { on in
                    loginError = LoginItem.set(on)
                    loginItem = LoginItem.isEnabled
                }))
                if let e = loginError { Text(e).font(.caption).foregroundStyle(.red) }
                Toggle("Убирать иконку из Dock, когда окно закрыто", isOn: $hideDock)
                Text("Приложение продолжает работать в менюбаре: MCP-сервер, агент и напоминания.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onDisappear(perform: stopRecording)
    }

    func resched() {
        MainActor.assumeIsolated { ReminderScheduler.shared.reschedule(AppEnvironment.shared.model.tasks, force: true) }
    }

    func startRecording() {
        recording = true
        HotKeyCenter.shared.unregister()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = HotKeyCombo.carbonModifiers(e.modifierFlags)
            if e.keyCode == 53 { stopRecording(); return nil } // esc
            guard mods != 0 else { return nil } // need at least one modifier
            apply(HotKeyCombo(keyCode: UInt32(e.keyCode), modifiers: mods))
            return nil
        }
    }

    func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        if recording { HotKeyCenter.shared.register(combo) }
        recording = false
    }

    func apply(_ c: HotKeyCombo) {
        combo = c
        HotKeyCombo.saved = c
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = false
        HotKeyCenter.shared.register(c)
    }
}

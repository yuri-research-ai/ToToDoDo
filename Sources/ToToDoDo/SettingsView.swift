import AppKit
import Core
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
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

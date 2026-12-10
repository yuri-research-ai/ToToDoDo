import AppKit
import Core
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            AgentSettings()
                .tabItem { Label("Agent", systemImage: "sparkles") }
            ConnectAIView()
                .tabItem { Label("Connect AI", systemImage: "link") }
            UpdatesSettings()
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
            DiagnosticsSettings()
                .tabItem { Label("Diagnostics", systemImage: "stethoscope") }
        }
        .frame(width: 620, height: 560)
        .padding()
    }
}

struct UpdatesSettings: View {
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        Form {
            LabeledContent("Current version", value: updates.currentVersion)
            if updates.isAvailable {
                Toggle("Update automatically", isOn: Binding(
                    get: { updates.automaticallyUpdates },
                    set: { updates.automaticallyUpdates = $0 }
                ))
                HStack {
                    Button("Check Now") { updates.checkNow() }
                    if let d = updates.lastCheck {
                        Text("Checked \(d.formatted(.relative(presentation: .named)))")
                            .foregroundStyle(.secondary)
                    }
                }
                if let v = updates.readyVersion {
                    HStack {
                        Text("Update \(v) is ready")
                        Button("Restart") { updates.restartToUpdate() }
                    }
                }
                if let e = updates.lastError {
                    Text(e).foregroundStyle(.secondary).sFont(.caption)
                }
            } else {
                Text("Updates work only in the packaged app.")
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
            Picker("Log level", selection: $logLevel) {
                Text("debug").tag("debug")
                Text("info").tag("info")
            }
            .onChange(of: logLevel) { _, new in
                Log.shared.level = LogLevel(name: new) ?? .debug
                Log.shared.info(.lifecycle, "log level changed", ["level": .string(new)])
            }
            HStack {
                Button("Open Logs Folder") {
                    try? FileManager.default.createDirectory(at: Log.shared.directory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(Log.shared.directory)
                }
                Button("Copy Diagnostics") {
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
            Section("Quick entry") {
                LabeledContent("Shortcut") {
                    HStack {
                        Text(recording ? "Press a shortcut…" : combo.display)
                            .sFont(.body, design: .monospaced)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                        Button(recording ? "Cancel" : "Change") { recording ? stopRecording() : startRecording() }
                        Button("Default") { apply(.default) }.disabled(combo == .default)
                    }
                }
                Text("Opens a panel over any app: text plus tokens !1, #tag, @today, @tomorrow, links.")
                    .sFont(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("Remind about due dates", isOn: $reminders)
                Toggle("Morning digest", isOn: $digest)
                Stepper("Time: \(hour):00", value: $hour, in: 5...12)
            }
            .onChange(of: reminders) { _, _ in resched() }
            .onChange(of: digest) { _, _ in resched() }
            .onChange(of: hour) { _, _ in resched() }
            Section("System") {
                Toggle("Launch at login", isOn: Binding(get: { loginItem }, set: { on in
                    loginError = LoginItem.set(on)
                    loginItem = LoginItem.isEnabled
                }))
                if let e = loginError { Text(e).sFont(.caption).foregroundStyle(.red) }
                Toggle("Hide the Dock icon when the window is closed", isOn: $hideDock)
                Text("The app keeps running in the menu bar: MCP server, agent and reminders.")
                    .sFont(.caption).foregroundStyle(.secondary)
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

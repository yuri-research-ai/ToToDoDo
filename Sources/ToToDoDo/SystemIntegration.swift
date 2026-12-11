import AppKit
import Combine
import Core
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Due-date reminders and the morning digest, rescheduled when tasks change.
@MainActor
final class ReminderScheduler {
    static let shared = ReminderScheduler()
    private var cancellable: AnyCancellable?
    private var lastSignature = ""

    var reminderHour: Int {
        let h = UserDefaults.standard.integer(forKey: "reminderHour")
        return h == 0 ? 9 : h
    }
    var digestEnabled: Bool { UserDefaults.standard.object(forKey: "digestEnabled") as? Bool ?? true }
    var remindersEnabled: Bool { UserDefaults.standard.object(forKey: "remindersEnabled") as? Bool ?? true }

    func start(model: AppModel) {
        cancellable = model.$tasks
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] tasks in self?.reschedule(tasks) }
    }

    func reschedule(_ tasks: [TaskItem], force: Bool = false) {
        let n = Notifier.shared
        let cal = Calendar.current
        let now = Date()
        let open = tasks.filter(\.isOpen)
        let due = open.filter { t in t.dueAt.map { cal.startOfDay(for: $0) >= cal.startOfDay(for: now) } ?? false }
            .sorted { $0.dueAt! < $1.dueAt! }
            .prefix(50)
        let signature = due.map { "\($0.id)\($0.dueAt!.timeIntervalSince1970)\($0.title)" }.joined()
            + "|\(open.filter { $0.isInToday(now: now) }.count)|\(open.filter { $0.isOverdue(now: now) }.count)|\(reminderHour)|\(digestEnabled)|\(remindersEnabled)"
        guard force || signature != lastSignature else { return }
        lastSignature = signature

        n.removePending(prefix: "due-")
        if remindersEnabled {
            for t in due {
                var fire = cal.date(bySettingHour: reminderHour, minute: 0, second: 0, of: t.dueAt!)!
                if fire <= now {
                    // Due today and the hour has passed: remind once, shortly.
                    let key = "dueNotified-\(t.id)-\(Int(cal.startOfDay(for: now).timeIntervalSince1970))"
                    if UserDefaults.standard.bool(forKey: key) { continue }
                    UserDefaults.standard.set(true, forKey: key)
                    fire = now.addingTimeInterval(60)
                }
                n.schedule(id: "due-\(t.id)", at: fire, title: "Due: \(t.title)", body: t.project.map { "Project \($0)" } ?? "Today",
                           category: .due, info: ["task": t.id])
            }
        }

        n.remove(ids: ["digest"])
        if digestEnabled {
            var next = cal.date(bySettingHour: reminderHour, minute: 0, second: 0, of: now)!
            if next <= now { next = cal.date(byAdding: .day, value: 1, to: next)! }
            // Counts as of that morning: flagged + due by then + overdue.
            let endOfThatDay = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: next))!
            let todayCount = open.filter { $0.today || ($0.dueAt.map { $0 < endOfThatDay } ?? false) || ($0.startAt.map { $0 < endOfThatDay } ?? false) }.count
            let overdue = open.filter { ($0.dueAt.map { $0 < cal.startOfDay(for: next) } ?? false) }.count
            let inbox = open.filter { $0.status == .inbox }.count
            var body = "Today: \(todayCount)"
            if overdue > 0 { body += ", overdue: \(overdue)" }
            if inbox > 0 { body += ", in Inbox: \(inbox)" }
            n.schedule(id: "digest", at: next, title: "Good morning", body: body, category: .info, info: ["window": "main"])
        }
        Log.shared.debug(.notify, "rescheduled", ["due": .int(due.count), "digest": .bool(digestEnabled)])
    }
}

/// Links and text from other apps: Dock icon drops, Services menu, window drops.
@MainActor
enum ExternalInput {
    static func handle(urls: [URL], model: AppModel) {
        for u in urls {
            if u.isFileURL {
                if u.pathExtension == "webloc", let d = try? Data(contentsOf: u),
                   let plist = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
                   let s = plist["URL"] as? String {
                    model.importText(s)
                } else if let text = try? String(contentsOf: u, encoding: .utf8), text.count < 20_000 {
                    model.importText(text)
                } else {
                    model.importText(u.absoluteString, title: u.lastPathComponent)
                }
            } else {
                model.importText(u.absoluteString)
            }
        }
        Log.shared.info(.ui, "external input", ["urls": .int(urls.count)])
        model.sidebar = .inbox
        OpenWindow.open("main")
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Item providers dropped on the window outside a row.
    static func load(_ providers: [NSItemProvider], model: AppModel) -> Bool {
        var accepted = false
        for p in providers {
            if p.canLoadObject(ofClass: URL.self) {
                accepted = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in handle(urls: [url], model: model) }
                }
            } else if p.canLoadObject(ofClass: String.self) {
                accepted = true
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    guard let s else { return }
                    Task { @MainActor in
                        if TaskDrag.ids(s) == nil { model.importText(s) }
                    }
                }
            }
        }
        return accepted
    }
}

/// `NSServices` handler: "Create Task in ToToDoDo" for selected text in any app.
final class ServiceProvider: NSObject {
    @objc func addToBaU(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        add(pboard, kind: .bau)
    }

    @objc func addToResearch(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        add(pboard, kind: .research)
    }

    /// The pre-0.4.6 service name, in case the system still has it cached.
    @objc func createTask(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        add(pboard, kind: .bau)
    }

    private func add(_ pboard: NSPasteboard, kind: TaskKind) {
        let text = pboard.string(forType: .string) ?? pboard.string(forType: .URL) ?? ""
        guard !text.isEmpty else { return }
        MainActor.assumeIsolated {
            let model = AppEnvironment.shared.model
            if let t = model.importText(text, kind: kind) {
                Notifier.shared.post(id: "svc-\(t.id)", title: "Added to \(kind.title)", body: t.title, category: .info, info: ["task": t.id])
            }
            Log.shared.info(.ui, "service add task", ["kind": .string(kind.rawValue)])
        }
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            Log.shared.info(.lifecycle, "login item", ["enabled": .bool(on)])
            return nil
        } catch {
            Log.shared.error(.lifecycle, "login item failed", ["error": .string(error.localizedDescription)])
            return error.localizedDescription
        }
    }
}

/// Shows the Dock icon only while the main window is open (closing it leaves the menu bar item).
@MainActor
enum DockPolicy {
    static var hideWhenClosed: Bool { UserDefaults.standard.object(forKey: "hideDockWhenClosed") as? Bool ?? true }

    static func start() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                DispatchQueue.main.async {
                    guard hideWhenClosed else { return }
                    let visible = NSApp.windows.contains { w in
                        w !== closing && w.isVisible && w.canBecomeMain && !(w is NSPanel) && w.styleMask.contains(.titled)
                    }
                    if !visible { NSApp.setActivationPolicy(.accessory) }
                }
            }
        }
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let w = note.object as? NSWindow, !(w is NSPanel), w.canBecomeMain else { return }
            MainActor.assumeIsolated {
                if NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
    }
}

/// Finds the YouTrack address from the user's Claude Code MCP config (`~/.claude.json`):
/// a server whose name contains "youtrack", its `YOUTRACK_URL`/`*_URL` env or `url`.
/// Only scheme and host are kept; tokens and other values are never read into the app.
enum YouTrackBase {
    static func detect() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
        guard let d = try? Data(contentsOf: url), let root = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        var scopes: [[String: Any]] = []
        if let s = root["mcpServers"] as? [String: Any] { scopes.append(s) }
        for case let p as [String: Any] in (root["projects"] as? [String: Any])?.values.map({ $0 }) ?? [] {
            if let s = p["mcpServers"] as? [String: Any] { scopes.append(s) }
        }
        for servers in scopes {
            for (name, value) in servers where name.lowercased().contains("youtrack") {
                guard let cfg = value as? [String: Any] else { continue }
                var candidates: [String] = []
                if let env = cfg["env"] as? [String: Any] {
                    for (k, v) in env where k.uppercased().hasSuffix("_URL") { if let s = v as? String { candidates.append(s) } }
                }
                if let u = cfg["url"] as? String { candidates.append(u) }
                for c in candidates {
                    if let u = URL(string: c), let scheme = u.scheme, ["http", "https"].contains(scheme), let host = u.host {
                        return "\(scheme)://\(host)" + (u.port.map { ":\($0)" } ?? "")
                    }
                }
            }
        }
        return nil
    }

    /// Fills the setting once if it is empty.
    static func fillIfEmpty() {
        let key = "youtrackBaseURL"
        guard (UserDefaults.standard.string(forKey: key) ?? "").isEmpty, let b = detect() else { return }
        UserDefaults.standard.set(b, forKey: key)
        Log.shared.info(.ui, "youtrack base detected", ["url": .string(b)])
    }
}

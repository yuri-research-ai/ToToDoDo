import AgentRunner
import AppKit
import Core
import UserNotifications

/// System notifications with action buttons. Only works from a real app bundle.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    enum Category: String {
        case permission = "PERMISSION"
        case due = "DUE"
        case agentFailed = "AGENT_FAILED"
        case info = "INFO"
    }

    enum Action: String {
        case allowOnce = "ALLOW_ONCE"
        case allowAlways = "ALLOW_ALWAYS"
        case deny = "DENY"
        case done = "DONE"
        case snooze = "SNOOZE"
        case open = "OPEN"
    }

    var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    /// Set by the app: route notification actions.
    var onPermissionAnswer: ((String, PermissionDecision) -> Void)?
    var onTaskDone: ((String) -> Void)?
    var onTaskSnooze: ((String) -> Void)?
    var onOpen: ((String?) -> Void)?

    func setUp() {
        guard available else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.setNotificationCategories([
            UNNotificationCategory(identifier: Category.permission.rawValue, actions: [
                UNNotificationAction(identifier: Action.allowOnce.rawValue, title: "Разрешить раз"),
                UNNotificationAction(identifier: Action.allowAlways.rawValue, title: "Всегда разрешать"),
                UNNotificationAction(identifier: Action.deny.rawValue, title: "Запретить", options: [.destructive]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.due.rawValue, actions: [
                UNNotificationAction(identifier: Action.done.rawValue, title: "Готово"),
                UNNotificationAction(identifier: Action.snooze.rawValue, title: "Отложить на завтра"),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.agentFailed.rawValue, actions: [
                UNNotificationAction(identifier: Action.open.rawValue, title: "Открыть", options: [.foreground]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.info.rawValue, actions: [], intentIdentifiers: []),
        ])
        c.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            Log.shared.info(.notify, "authorization", ["granted": .bool(granted), "error": .of(error?.localizedDescription)])
        }
    }

    func post(id: String, title: String, body: String, category: Category, info: [String: String] = [:], sound: Bool = false) {
        Log.shared.info(.notify, "post", ["id": .string(id), "category": .string(category.rawValue), "title": .string(title)])
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category.rawValue
        content.userInfo = info
        if sound { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { err in
            if let err { Log.shared.warn(.notify, "post failed", ["id": .string(id), "error": .string(err.localizedDescription)]) }
        }
    }

    func schedule(id: String, at date: Date, title: String, body: String, category: Category, info: [String: String]) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category.rawValue
        content.userInfo = info
        content.sound = .default
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    func remove(ids: [String]) {
        guard available, !ids.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    func removePending(prefix: String) {
        guard available else { return }
        UNUserNotificationCenter.current().getPendingNotificationRequests { reqs in
            let ids = reqs.map(\.identifier).filter { $0.hasPrefix(prefix) }
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo as? [String: String] ?? [:]
        let nid = response.notification.request.identifier
        await MainActor.run {
            Log.shared.info(.notify, "action", ["action": .string(action), "id": .string(nid)])
            switch Action(rawValue: action) {
            case .allowOnce: if let id = info["permission"] { onPermissionAnswer?(id, .allowOnce) }
            case .allowAlways: if let id = info["permission"] { onPermissionAnswer?(id, .allowAlways) }
            case .deny: if let id = info["permission"] { onPermissionAnswer?(id, .deny) }
            case .done: if let id = info["task"] { onTaskDone?(id) }
            case .snooze: if let id = info["task"] { onTaskSnooze?(id) }
            case .open, .none: onOpen?(info["task"] ?? info["window"])
            }
        }
    }
}

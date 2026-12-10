import Core
import Foundation

/// Runs MCP server syncs on a per-server interval (0 = off). State lives in UserDefaults.
@MainActor
public final class SyncScheduler: ObservableObject {
    public static let choices: [Int] = [0, 30, 60, 120, 240, 480]

    private weak var runner: AgentRunner?
    private var timer: Timer?
    private let defaults: UserDefaults
    public var now: () -> Date = { Date() }

    public init(runner: AgentRunner, defaults: UserDefaults = .standard) {
        self.runner = runner
        self.defaults = defaults
    }

    public func interval(_ server: String) -> Int { defaults.integer(forKey: "syncInterval.\(server)") }

    public func setInterval(_ server: String, minutes: Int) {
        defaults.set(minutes, forKey: "syncInterval.\(server)")
        Log.shared.info(.agent, "sync interval", ["server": .string(server), "minutes": .int(minutes)])
        objectWillChange.send()
    }

    public func lastRun(_ server: String) -> Date? { defaults.object(forKey: "syncLast.\(server)") as? Date }

    public func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    /// Enqueues every connected server whose interval has elapsed. Returns their names.
    @discardableResult
    public func tick(servers: [String]? = nil) -> [String] {
        guard let runner else { return [] }
        var started: [String] = []
        for name in servers ?? runner.catalog.connected.map(\.name) {
            let minutes = interval(name)
            guard minutes > 0 else { continue }
            if let last = lastRun(name), now().timeIntervalSince(last) < TimeInterval(minutes * 60) { continue }
            defaults.set(now(), forKey: "syncLast.\(name)")
            runner.syncServer(name, trigger: "schedule")
            started.append(name)
        }
        if !started.isEmpty { Log.shared.info(.agent, "scheduled sync", ["servers": .string(started.joined(separator: ","))]) }
        return started
    }
}

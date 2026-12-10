import Core
import Foundation

/// Runs source syncs on a per-source interval (0 = off). State lives in UserDefaults.
@MainActor
public final class SyncScheduler: ObservableObject {
    public static let sources: [(LinkSource, String)] = [(.youtrack, "YouTrack"), (.slack, "Slack"), (.gdoc, "Google Docs / Sheets")]
    public static let choices: [Int] = [0, 30, 60, 120, 240, 480]

    private weak var runner: AgentRunner?
    private var timer: Timer?
    private let defaults: UserDefaults
    public var now: () -> Date = { Date() }

    public init(runner: AgentRunner, defaults: UserDefaults = .standard) {
        self.runner = runner
        self.defaults = defaults
    }

    public func interval(_ s: LinkSource) -> Int { defaults.integer(forKey: "syncInterval.\(s.rawValue)") }

    public func setInterval(_ s: LinkSource, minutes: Int) {
        defaults.set(minutes, forKey: "syncInterval.\(s.rawValue)")
        Log.shared.info(.agent, "sync interval", ["source": .string(s.rawValue), "minutes": .int(minutes)])
        objectWillChange.send()
    }

    public func lastRun(_ s: LinkSource) -> Date? { defaults.object(forKey: "syncLast.\(s.rawValue)") as? Date }

    public func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    /// Enqueues every source whose interval has elapsed. Returns what was enqueued.
    @discardableResult
    public func tick() -> [LinkSource] {
        guard let runner else { return [] }
        var started: [LinkSource] = []
        for (s, _) in Self.sources {
            let minutes = interval(s)
            guard minutes > 0 else { continue }
            if let last = lastRun(s), now().timeIntervalSince(last) < TimeInterval(minutes * 60) { continue }
            defaults.set(now(), forKey: "syncLast.\(s.rawValue)")
            runner.sync(s, trigger: "schedule")
            started.append(s)
        }
        if !started.isEmpty { Log.shared.info(.agent, "scheduled sync", ["sources": .string(started.map(\.rawValue).joined(separator: ","))]) }
        return started
    }
}

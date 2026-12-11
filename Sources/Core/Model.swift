import Foundation

public enum TaskStatus: String, Codable, CaseIterable, Sendable {
    case inbox, todo, doing, waiting, done, dropped

    public var isOpen: Bool { self != .done && self != .dropped }

    public var title: String {
        switch self {
        case .inbox: "Inbox"
        case .todo: "To Do"
        case .doing: "In Progress"
        case .waiting: "Waiting"
        case .done: "Done"
        case .dropped: "Dropped"
        }
    }
}

public enum LinkSource: String, Codable, CaseIterable, Sendable {
    case youtrack, slack, gdoc, gsheet, github, other

    public var title: String {
        switch self {
        case .youtrack: "YouTrack"
        case .slack: "Slack"
        case .gdoc: "Google Docs"
        case .gsheet: "Google Sheets"
        case .github: "GitHub"
        case .other: "Link"
        }
    }

    /// Guess the source from a URL dropped into the app.
    public static func guess(url: URL) -> LinkSource {
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        if host.contains("youtrack") || path.contains("/youtrack/") { return .youtrack }
        if host.hasSuffix("slack.com") { return .slack }
        if host == "docs.google.com" {
            if path.hasPrefix("/spreadsheets") { return .gsheet }
            return .gdoc
        }
        if host == "github.com" { return .github }
        return .other
    }
}

public struct TaskLink: Codable, Equatable, Identifiable, Sendable, Hashable {
    public var id: String
    public var taskID: String
    public var source: LinkSource
    public var externalID: String
    public var url: String?
    public var externalTitle: String?
    public var externalStatus: String?
    public var lastSeenAt: Date?
    /// Set when the source no longer lists the item as open (sync_report) or the
    /// agent confirmed closing it there.
    public var closedInSourceAt: Date?
    /// The task that mirrors the external item: sync updates it and closing it closes the item.
    /// Other tasks may link the same item as related (e.g. subtasks of one issue); those
    /// are never synced or closed in the source.
    public var primary: Bool

    public init(id: String = ULID.make(), taskID: String, source: LinkSource, externalID: String, url: String? = nil,
                externalTitle: String? = nil, externalStatus: String? = nil, lastSeenAt: Date? = nil, closedInSourceAt: Date? = nil,
                primary: Bool = true) {
        self.primary = primary
        self.id = id
        self.taskID = taskID
        self.source = source
        self.externalID = externalID
        self.url = url
        self.externalTitle = externalTitle
        self.externalStatus = externalStatus
        self.lastSeenAt = lastSeenAt
        self.closedInSourceAt = closedInSourceAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        taskID = try c.decode(String.self, forKey: .taskID)
        source = try c.decode(LinkSource.self, forKey: .source)
        externalID = try c.decode(String.self, forKey: .externalID)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        externalTitle = try c.decodeIfPresent(String.self, forKey: .externalTitle)
        externalStatus = try c.decodeIfPresent(String.self, forKey: .externalStatus)
        lastSeenAt = try c.decodeIfPresent(Date.self, forKey: .lastSeenAt)
        closedInSourceAt = try c.decodeIfPresent(Date.self, forKey: .closedInSourceAt)
        primary = try c.decodeIfPresent(Bool.self, forKey: .primary) ?? true
    }
}

/// The user's two kinds of work: business as usual and research.
public enum TaskKind: String, Codable, CaseIterable, Sendable, Hashable {
    case bau, research

    public var title: String { self == .bau ? "BaU" : "Research" }
    public var icon: String { self == .bau ? "briefcase" : "flask" }
}

public struct TaskItem: Codable, Equatable, Identifiable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var notes: String
    public var status: TaskStatus
    /// 0 (P0, most urgent) ... 3 (P3).
    public var priority: Int
    public var priorityLocked: Bool
    public var today: Bool
    public var dueAt: Date?
    public var sortKey: String
    public var project: String?
    public var tags: [String]
    public var createdBy: String
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?
    public var completedBy: String?
    public var links: [TaskLink]
    public var kind: TaskKind
    /// From this day the task shows up in Today.
    public var startAt: Date?

    public init(id: String = ULID.make(), title: String, notes: String = "", status: TaskStatus = .todo, priority: Int = 2,
                priorityLocked: Bool = false, today: Bool = false, dueAt: Date? = nil, sortKey: String = FractionalIndex.initial,
                project: String? = nil, tags: [String] = [], createdBy: String = "user", createdAt: Date = Date(),
                updatedAt: Date = Date(), completedAt: Date? = nil, completedBy: String? = nil, links: [TaskLink] = [],
                kind: TaskKind = .bau, startAt: Date? = nil) {
        self.kind = kind
        self.startAt = startAt
        self.id = id
        self.title = title
        self.notes = notes
        self.status = status
        self.priority = priority
        self.priorityLocked = priorityLocked
        self.today = today
        self.dueAt = dueAt
        self.sortKey = sortKey
        self.project = project
        self.tags = tags
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
        self.completedBy = completedBy
        self.links = links
    }

    /// Event snapshots written before `kind` existed decode as BaU.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        notes = try c.decode(String.self, forKey: .notes)
        status = try c.decode(TaskStatus.self, forKey: .status)
        priority = try c.decode(Int.self, forKey: .priority)
        priorityLocked = try c.decode(Bool.self, forKey: .priorityLocked)
        today = try c.decode(Bool.self, forKey: .today)
        dueAt = try c.decodeIfPresent(Date.self, forKey: .dueAt)
        sortKey = try c.decode(String.self, forKey: .sortKey)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        tags = try c.decode([String].self, forKey: .tags)
        createdBy = try c.decode(String.self, forKey: .createdBy)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        completedBy = try c.decodeIfPresent(String.self, forKey: .completedBy)
        links = try c.decode([TaskLink].self, forKey: .links)
        kind = try c.decodeIfPresent(TaskKind.self, forKey: .kind) ?? .bau
        startAt = try c.decodeIfPresent(Date.self, forKey: .startAt)
    }

    public var isOpen: Bool { status.isOpen }
    public var isFromAgent: Bool { createdBy != "user" }

    public func isOverdue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard isOpen, let d = dueAt else { return false }
        return d < calendar.startOfDay(for: now)
    }

    public func isDueToday(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard isOpen, let d = dueAt else { return false }
        return calendar.isDate(d, inSameDayAs: now)
    }

    /// The start day has come.
    public func hasStarted(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let s = startAt else { return false }
        return calendar.startOfDay(for: s) <= calendar.startOfDay(for: now)
    }

    /// Shown in "Today": flagged, started, due today or overdue.
    public func isInToday(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        isOpen && (today || hasStarted(now: now, calendar: calendar) || isDueToday(now: now, calendar: calendar) || isOverdue(now: now, calendar: calendar))
    }
}

/// Fields an update may change; nil means "leave as is".
public struct TaskPatch: Sendable, Equatable {
    public var title: String?
    public var notes: String?
    public var status: TaskStatus?
    public var priority: Int?
    public var priorityLocked: Bool?
    public var today: Bool?
    public var dueAt: Date??
    public var sortKey: String?
    public var project: String??
    public var tags: [String]?
    /// When the task was finished (e.g. the resolve time in the source). Only used for done/dropped tasks.
    public var completedAt: Date?
    public var kind: TaskKind?
    public var startAt: Date??

    public init(title: String? = nil, notes: String? = nil, status: TaskStatus? = nil, priority: Int? = nil,
                priorityLocked: Bool? = nil, today: Bool? = nil, dueAt: Date?? = nil, sortKey: String? = nil,
                project: String?? = nil, tags: [String]? = nil, completedAt: Date? = nil, kind: TaskKind? = nil, startAt: Date?? = nil) {
        self.kind = kind
        self.startAt = startAt
        self.title = title
        self.notes = notes
        self.status = status
        self.priority = priority
        self.priorityLocked = priorityLocked
        self.today = today
        self.dueAt = dueAt
        self.sortKey = sortKey
        self.project = project
        self.tags = tags
        self.completedAt = completedAt
    }

    public var isEmpty: Bool { self == TaskPatch() }
}

public enum OutboxAction: String, Codable, CaseIterable, Sendable { case close, reopen, comment }
public enum OutboxState: String, Codable, CaseIterable, Sendable { case pending, claimed, done, failed }

public struct OutboxItem: Codable, Equatable, Identifiable, Sendable, Hashable {
    public var id: String
    public var taskID: String
    public var linkID: String
    public var action: OutboxAction
    public var state: OutboxState
    public var payload: String?
    public var claimedBy: String?
    public var error: String?
    public var traceID: String?
    public var createdAt: Date
    public var updatedAt: Date
    /// Not handed to agents before this time: the undo window after a UI action.
    public var notBefore: Date
}

public struct TaskEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: Int64
    public var taskID: String?
    public var actor: String
    public var kind: String
    public var summary: String
    public var traceID: String?
    public var createdAt: Date
    public var undone: Bool
}

public enum AgentRunStatus: String, Codable, CaseIterable, Sendable {
    case queued, running, waitingPermission = "waiting_permission", succeeded, failed, cancelled, timedOut = "timed_out"

    public var isActive: Bool { self == .running || self == .waitingPermission }
    public var isFinished: Bool { !isActive && self != .queued }
}

public struct AgentRunRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var profile: String
    public var trigger: String
    public var prompt: String
    public var command: String
    public var status: AgentRunStatus
    public var createdAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    public var exitCode: Int?
    public var logTail: String
    public var traceID: String?
    public var error: String?

    public init(id: String, profile: String, trigger: String, prompt: String, command: String, status: AgentRunStatus,
                createdAt: Date, startedAt: Date?, finishedAt: Date?, exitCode: Int?, logTail: String, traceID: String?, error: String?) {
        self.id = id
        self.profile = profile
        self.trigger = trigger
        self.prompt = prompt
        self.command = command
        self.status = status
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.exitCode = exitCode
        self.logTail = logTail
        self.traceID = traceID
        self.error = error
    }

    public var duration: TimeInterval? {
        guard let s = startedAt else { return nil }
        return (finishedAt ?? Date()).timeIntervalSince(s)
    }
}

import Core
import Foundation
import MCPServer

public struct PermissionRequest: Identifiable, Equatable, Sendable {
    public let id: String
    public let runID: String
    public let profileID: String
    public let tool: String
    /// The part of the input a rule can match (Bash command, file path), if any.
    public let argument: String?
    public let input: JSONValue
    public let created: Date
    public let deadline: Date

    public var suggestedRule: String { HarnessProfile.rule(tool: tool, argument: argument) }
}

public enum PermissionDecision: String, Sendable {
    case allowOnce = "allow_once"
    case allowAlways = "allow_always"
    case deny
    case timeout

    public var allows: Bool { self == .allowOnce || self == .allowAlways }
}

/// Holds permission questions from running agents until the user answers or
/// the profile's timeout denies them.
public final class PermissionBroker: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String: (PermissionRequest, CheckedContinuation<PermissionDecision, Never>)] = [:]
    private var runs: [String: String] = [:] // run id -> profile id
    private let profiles: ProfileStore

    /// Called (off the main thread) whenever the pending list changes.
    public var onChange: (@Sendable ([PermissionRequest]) -> Void)?

    public init(profiles: ProfileStore) { self.profiles = profiles }

    public func registerRun(_ runID: String, profile: String) { lock.withLock { runs[runID] = profile } }

    public func endRun(_ runID: String) {
        let toDeny: [CheckedContinuation<PermissionDecision, Never>] = lock.withLock {
            runs[runID] = nil
            let ids = pending.filter { $0.value.0.runID == runID }.map(\.key)
            return ids.compactMap { pending.removeValue(forKey: $0)?.1 }
        }
        toDeny.forEach { $0.resume(returning: .deny) }
        if !toDeny.isEmpty { changed() }
    }

    public var current: [PermissionRequest] {
        lock.withLock { pending.values.map(\.0).sorted { $0.created < $1.created } }
    }

    public func pendingCount(run: String) -> Int {
        lock.withLock { pending.values.filter { $0.0.runID == run }.count }
    }

    private func changed() {
        let list = current
        onChange?(list)
    }

    static func argument(tool: String, input: JSONValue) -> String? {
        for k in ["command", "file_path", "path", "url", "pattern"] {
            if let v = input[k]?.string { return v }
        }
        return nil
    }

    /// Ask the user. Returns immediately if a profile rule already allows the call.
    public func request(runID: String, tool: String, input: JSONValue, trace: String?) async -> PermissionDecision {
        guard let profileID = lock.withLock({ runs[runID] }), let profile = profiles.get(profileID) else {
            Log.shared.warn(.permission, "request without an active run, denied", ["tool": .string(tool), "run": .string(runID)], trace: trace)
            return .deny
        }
        let arg = Self.argument(tool: tool, input: input)
        if HarnessProfile.matches(rules: profile.allowedTools, tool: tool, argument: arg) {
            Log.shared.info(.permission, "allowed by rule", ["tool": .string(tool), "profile": .string(profileID)], trace: trace)
            return .allowOnce
        }
        if profile.approval != .ask, ReadOnlyPolicy.isReadOnly(tool: tool, argument: arg) {
            Log.shared.info(.permission, "allowed read-only", ["tool": .string(tool), "argument": .of(arg), "profile": .string(profileID)], trace: trace)
            return .allowOnce
        }
        let now = Date()
        let req = PermissionRequest(id: ULID.make(), runID: runID, profileID: profileID, tool: tool, argument: arg, input: input,
                                    created: now, deadline: now.addingTimeInterval(TimeInterval(profile.permissionTimeoutSeconds)))
        Log.shared.info(.permission, "requested", ["id": .string(req.id), "tool": .string(tool), "argument": .of(arg),
                                                   "input": .json(input.encodedString()), "run": .string(runID)], trace: trace)
        let decision: PermissionDecision = await withCheckedContinuation { cont in
            lock.withLock { pending[req.id] = (req, cont) }
            changed()
            let id = req.id
            let wait = UInt64(max(1, profile.permissionTimeoutSeconds)) * 1_000_000_000
            Task.detached { [weak self] in
                try? await Task.sleep(nanoseconds: wait)
                self?.resolve(id, .timeout, by: "timeout")
            }
        }
        if decision == .allowAlways {
            profiles.allowAlways(profile: profileID, rule: req.suggestedRule)
        }
        Log.shared.info(.permission, "answered", ["id": .string(req.id), "tool": .string(tool), "decision": .string(decision.rawValue)], trace: trace)
        return decision
    }

    /// The user's answer (from the window or a notification).
    public func answer(_ id: String, _ d: PermissionDecision, by who: String = "user") {
        resolve(id, d, by: who)
    }

    private func resolve(_ id: String, _ d: PermissionDecision, by who: String) {
        let entry = lock.withLock { pending.removeValue(forKey: id) }
        guard let (req, cont) = entry else { return }
        Log.shared.info(.permission, "resolved", ["id": .string(id), "decision": .string(d.rawValue), "by": .string(who), "tool": .string(req.tool)])
        cont.resume(returning: d)
        changed()
    }

    /// `--permission-prompt-tool mcp__totododo__permission_prompt` for Claude Code.
    public func claudePermissionTool() -> MCPTool {
        MCPTool(
            name: "permission_prompt",
            description: "Internal: Claude Code asks ToToDoDo's user whether a tool call may run. Only works for agent runs started by ToToDoDo.",
            inputSchema: ["type": "object", "properties": [
                "tool_name": ["type": "string"],
                "input": ["type": "object"],
                "tool_use_id": ["type": "string"],
            ], "required": ["tool_name", "input"]],
            structured: false
        ) { [weak self] args, ctx in
            guard let self else { return ["behavior": "deny", "message": "ToToDoDo is shutting down"] }
            let tool = args["tool_name"]?.string ?? "?"
            let input = args["input"] ?? [:]
            let d = await self.request(runID: ctx.runID ?? "", tool: tool, input: input, trace: ctx.traceID)
            if d.allows {
                return ["behavior": "allow", "updatedInput": input]
            }
            let msg = d == .timeout ? "No answer from the user in time; denied. Do not retry this action; continue without it or stop."
                                    : "The user denied this action. Do not retry it; continue without it or stop."
            return ["behavior": "deny", "message": .string(msg)]
        }
    }
}

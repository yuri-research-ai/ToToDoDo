import Core
import Foundation

/// One step of an agent run, normalised across harnesses for the "Агент" window.
public struct AgentStep: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case info, text, thinking, toolCall, toolResult, permission, error, result
    }

    public var id: Int
    public var time: Date
    public var kind: Kind
    public var title: String
    public var detail: String
    public var toolUseID: String?
    public var isError: Bool

    public init(id: Int = 0, time: Date = Date(), kind: Kind, title: String, detail: String = "", toolUseID: String? = nil, isError: Bool = false) {
        self.id = id
        self.time = time
        self.kind = kind
        self.title = title
        self.detail = detail
        self.toolUseID = toolUseID
        self.isError = isError
    }
}

/// Final outcome reported by the harness itself (if any).
public struct HarnessResult: Equatable, Sendable {
    public var success: Bool
    public var summary: String
    public var costUSD: Double?
    public var turns: Int?
    public var deniedTools: [String]
}

func short(_ s: String, _ n: Int = 300) -> String {
    let one = s.replacingOccurrences(of: "\n", with: " ")
    return one.count > n ? String(one.prefix(n)) + "…" : one
}

/// Parses `claude -p --output-format stream-json --verbose` lines.
public struct ClaudeStreamParser: Sendable {
    public init() {}

    public func parse(_ line: String) -> (steps: [AgentStep], result: HarnessResult?) {
        guard let m = try? JSONValue.parse(line) else {
            let t = line.trimmingCharacters(in: .whitespaces)
            return (t.isEmpty ? [] : [AgentStep(kind: .info, title: short(t, 200))], nil)
        }
        switch m["type"]?.string {
        case "system":
            if m["subtype"]?.string == "init" {
                let servers = m["mcp_servers"]?.array?.compactMap { s -> String? in
                    guard let n = s["name"]?.string else { return nil }
                    return "\(n): \(s["status"]?.string ?? "?")"
                } ?? []
                let model = m["model"]?.string ?? ""
                return ([AgentStep(kind: .info, title: "Старт" + (model.isEmpty ? "" : " · \(model)"),
                                   detail: servers.isEmpty ? "" : "MCP: " + servers.joined(separator: ", "))], nil)
            }
            return ([], nil)
        case "assistant":
            var steps: [AgentStep] = []
            for c in m["message"]?["content"]?.array ?? [] {
                switch c["type"]?.string {
                case "text":
                    if let t = c["text"]?.string, !t.isEmpty { steps.append(AgentStep(kind: .text, title: short(t, 400), detail: t)) }
                case "thinking":
                    if let t = c["thinking"]?.string, !t.isEmpty { steps.append(AgentStep(kind: .thinking, title: short(t, 160), detail: t)) }
                case "tool_use":
                    let name = c["name"]?.string ?? "?"
                    let input = c["input"] ?? [:]
                    steps.append(AgentStep(kind: .toolCall, title: Self.describe(tool: name, input: input),
                                           detail: input.encodedString(pretty: true), toolUseID: c["id"]?.string))
                default: break
                }
            }
            return (steps, nil)
        case "user":
            var steps: [AgentStep] = []
            for c in m["message"]?["content"]?.array ?? [] where c["type"]?.string == "tool_result" {
                let isErr = c["is_error"]?.bool ?? false
                let text = Self.text(of: c["content"])
                steps.append(AgentStep(kind: .toolResult, title: isErr ? "Ошибка: \(short(text, 200))" : short(text, 200),
                                       detail: text, toolUseID: c["tool_use_id"]?.string, isError: isErr))
            }
            return (steps, nil)
        case "result":
            let isErr = m["is_error"]?.bool ?? (m["subtype"]?.string != "success")
            let denied = m["permission_denials"]?.array?.compactMap { $0["tool_name"]?.string } ?? []
            let summary = m["result"]?.string ?? m["subtype"]?.string ?? ""
            let r = HarnessResult(success: !isErr, summary: summary, costUSD: m["total_cost_usd"]?.double, turns: m["num_turns"]?.int, deniedTools: denied)
            var detail = summary
            if let c = r.costUSD { detail += String(format: "\n$%.4f", c) }
            if !denied.isEmpty { detail += "\nОтказано: " + denied.joined(separator: ", ") }
            return ([AgentStep(kind: .result, title: isErr ? "Завершено с ошибкой" : "Готово", detail: detail, isError: isErr)], r)
        default:
            return ([], nil)
        }
    }

    static func text(of v: JSONValue?) -> String {
        guard let v else { return "" }
        if let s = v.string { return s }
        if let a = v.array {
            return a.map { $0["text"]?.string ?? $0["tool_name"]?.string ?? $0.encodedString() }.joined(separator: "\n")
        }
        return v.encodedString()
    }

    /// "mcp__youtrack__update_issue ABC-1" style one-liners.
    static func describe(tool: String, input: JSONValue) -> String {
        let name = tool.hasPrefix("mcp__") ? tool.dropFirst(5).replacingOccurrences(of: "__", with: " · ") : tool
        let keys = ["command", "title", "external_id", "id", "issue_id", "query", "file_path", "url", "pattern", "description"]
        for k in keys {
            if let v = input[k]?.string, !v.isEmpty { return "\(name): \(short(v, 120))" }
        }
        return name
    }
}

import AppKit
import Core
import MCPServer
import SwiftUI

/// Copy-paste setup for MCP clients. The stdio bridge is preferred: it reads the
/// token from the app's data directory, so the client config holds no secret.
struct ConnectAIView: View {
    @LocalState private var copied: String?

    var exe: String { Bundle.main.executablePath ?? "/Applications/ToToDoDo.app/Contents/MacOS/ToToDoDo" }
    var env: AppEnvironment { AppEnvironment.shared }
    var url: String { env.mcp.map { "http://127.0.0.1:\($0.port)/mcp" } ?? "—" }

    var claudeCode: String { "claude mcp add --scope user totododo -- \(shellQuote(exe)) mcp-stdio" }

    var claudeDesktop: String {
        (["mcpServers": ["totododo": ["command": .string(exe), "args": ["mcp-stdio"]]]] as JSONValue).encodedString(pretty: true)
    }

    var opencode: String {
        (["mcp": ["totododo": ["type": "local", "command": [.string(exe), "mcp-stdio"], "enabled": true]]] as JSONValue).encodedString(pretty: true)
    }

    var genericStdio: String {
        (["command": .string(exe), "args": ["mcp-stdio"]] as JSONValue).encodedString(pretty: true)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: env.mcp == nil ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(env.mcp == nil ? .red : .green)
                    if let e = env.mcpError {
                        Text("MCP-сервер не запустился: \(e)")
                    } else {
                        Text("MCP-сервер работает: \(url)").textSelection(.enabled)
                    }
                }
                Text("Агент подключается через `ToToDoDo mcp-stdio`: мост сам берёт токен из папки приложения, поэтому в настройках клиента секретов нет. Если приложение не запущено, мост его запустит.")
                    .foregroundStyle(.secondary)

                Snippet(title: "Claude Code", note: "Выполните в терминале:", text: claudeCode, copied: $copied)
                Snippet(title: "Claude Desktop", note: "Добавьте в ~/Library/Application Support/Claude/claude_desktop_config.json:", text: claudeDesktop, copied: $copied)
                Snippet(title: "opencode", note: "Добавьте в opencode.json:", text: opencode, copied: $copied)
                Snippet(title: "Другой клиент (stdio)", note: "Команда и аргументы:", text: genericStdio, copied: $copied)

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Для клиентов, которые умеют только HTTP: адрес \(url) и заголовок `Authorization: Bearer <токен>`. Токен хранится в файле с правами 0600 и показывается только при копировании.")
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Скопировать адрес") { copy(url, "url") }
                            Button("Скопировать заголовок с токеном") {
                                if let t = try? String(contentsOf: AppPaths.tokenURL, encoding: .utf8) {
                                    copy("Authorization: Bearer \(t.trimmingCharacters(in: .whitespacesAndNewlines))", "token")
                                    Log.shared.info(.mcp, "token copied to clipboard by user")
                                }
                            }
                            if copied == "token" || copied == "url" { Text("Скопировано").foregroundStyle(.green) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: { Text("HTTP").font(.headline) }

                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Готовые задания для агента (MCP prompts): \(AgentPrompts.all.map(\.name).joined(separator: ", ")).")
                        Text("Они же лежат в папке integrations/ репозитория.").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: { Text("Задания").font(.headline) }
            }
            .padding(20)
        }
        .frame(minWidth: 560, minHeight: 520)
    }

    func copy(_ s: String, _ tag: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = tag
    }
}

struct Snippet: View {
    let title: String
    let note: String
    let text: String
    @Binding var copied: String?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Text(note).foregroundStyle(.secondary)
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button("Скопировать") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = title
                    }
                    if copied == title { Text("Скопировано").foregroundStyle(.green) }
                }
            }
        } label: { Text(title).font(.headline) }
    }
}

func shellQuote(_ s: String) -> String {
    if s.allSatisfy({ $0.isLetter || $0.isNumber || "/._-".contains($0) }) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

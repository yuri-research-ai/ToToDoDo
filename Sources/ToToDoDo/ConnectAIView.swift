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
                        Text("MCP server failed to start: \(e)")
                    } else {
                        Text("MCP server is running: \(url)").textSelection(.enabled)
                    }
                }
                Text("Agents connect through `ToToDoDo mcp-stdio`: the bridge reads the token from the app's folder, so client configs contain no secrets. If the app is not running, the bridge starts it.")
                    .foregroundStyle(.secondary)

                Snippet(title: "Claude Code", note: "Run in Terminal:", text: claudeCode, copied: $copied)
                Snippet(title: "Claude Desktop", note: "Add to ~/Library/Application Support/Claude/claude_desktop_config.json:", text: claudeDesktop, copied: $copied)
                Snippet(title: "opencode", note: "Add to opencode.json:", text: opencode, copied: $copied)
                Snippet(title: "Other client (stdio)", note: "Command and arguments:", text: genericStdio, copied: $copied)

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("For HTTP-only clients: address \(url) and header `Authorization: Bearer <token>`. The token is stored in a 0600 file and only shown when you copy it.")
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Copy Address") { copy(url, "url") }
                            Button("Copy header with token") {
                                if let t = try? String(contentsOf: AppPaths.tokenURL, encoding: .utf8) {
                                    copy("Authorization: Bearer \(t.trimmingCharacters(in: .whitespacesAndNewlines))", "token")
                                    Log.shared.info(.mcp, "token copied to clipboard by user")
                                }
                            }
                            if copied == "token" || copied == "url" { Text("Copied").foregroundStyle(.green) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: { Text("HTTP").sFont(.headline) }

                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ready-made agent prompts (MCP prompts): \(AgentPrompts.all.map(\.name).joined(separator: ", ")).")
                        Text("The same files are in the repository's integrations/ folder.").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: { Text("Prompts").sFont(.headline) }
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
                    .sFont(.callout, design: .monospaced)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = title
                    }
                    if copied == title { Text("Copied").foregroundStyle(.green) }
                }
            }
        } label: { Text(title).sFont(.headline) }
    }
}

func shellQuote(_ s: String) -> String {
    if s.allSatisfy({ $0.isLetter || $0.isNumber || "/._-".contains($0) }) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

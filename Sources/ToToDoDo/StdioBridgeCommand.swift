import Foundation
import MCPServer

enum StdioBridgeCommand {
    static func run() { StdioBridge.run() }
}

/// `ToToDoDo export-prompts <dir>` writes the agent prompts as Markdown files.
enum ExportPromptsCommand {
    static func run(_ dir: String) {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for p in AgentPrompts.all {
            let text = "<!-- Generated from Sources/MCPServer/Prompts.swift by `ToToDoDo export-prompts integrations`. -->\n\n" + p.text + "\n"
            try? text.write(to: url.appendingPathComponent("\(p.name).md"), atomically: true, encoding: .utf8)
            print("wrote \(p.name).md")
        }
    }
}

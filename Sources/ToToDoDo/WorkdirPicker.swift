import AgentRunner
import AppKit
import SwiftUI

/// Recently used agent working directories (paths with `~` for home).
enum RecentWorkdirs {
    static let key = "recentWorkdirs"

    static var all: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ path: String) {
        guard !path.isEmpty else { return }
        var list = all.filter { $0 != path }
        list.insert(path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(8)), forKey: key)
    }

    /// `/Users/me/x` → `~/x`.
    static func abbreviate(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    @MainActor
    static func choose(startingAt path: String) -> String? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.allowsMultipleSelection = false
        p.prompt = "Use Folder"
        p.message = "Working directory for the agent"
        if !path.isEmpty { p.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true) }
        guard p.runModal() == .OK, let url = p.url else { return nil }
        let s = abbreviate(url.path)
        add(s)
        return s
    }
}

/// Folder menu: an optional default, recent folders, and Choose….
/// `path == nil` means "use the default" (only when `defaultLabel` is set); "" means the agent folder (~/totododo-agent).
struct WorkdirPicker: View {
    @Binding var path: String?
    /// Title of the "use the profile's folder" entry; nil hides it.
    var defaultLabel: String?

    static func label(_ p: String) -> String { p.isEmpty ? "Agent folder (\(AgentFolder.displayPath))" : p }

    var current: String {
        if let path { return Self.label(path) }
        return defaultLabel ?? Self.label("")
    }

    var body: some View {
        Menu {
            if let defaultLabel {
                Button(defaultLabel) { path = nil }
                Divider()
            }
            Button(Self.label("")) { path = "" }
            let recents = RecentWorkdirs.all
            if !recents.isEmpty {
                Section("Recent") {
                    ForEach(recents, id: \.self) { r in Button(r) { path = r; RecentWorkdirs.add(r) } }
                }
            }
            Divider()
            Button("Choose…") {
                if let p = RecentWorkdirs.choose(startingAt: path ?? "") { path = p }
            }
        } label: {
            Label(current, systemImage: "folder").lineLimit(1).truncationMode(.middle)
        }
        .fixedSize(horizontal: false, vertical: true)
        .help("Working directory: Claude Code loads that folder's CLAUDE.md and its local/project MCP servers")
    }
}

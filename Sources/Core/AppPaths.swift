import Foundation

public enum AppPaths {
    public static let bundleID = "com.yuri-research-ai.totododo"

    /// `~/Library/Application Support/com.yuri-research-ai.totododo/`. Override with
    /// `TOTODODO_DATA_DIR` (used by tests and side-by-side dev builds).
    public static var dataDirectory: URL {
        if let o = ProcessInfo.processInfo.environment["TOTODODO_DATA_DIR"], !o.isEmpty {
            return URL(fileURLWithPath: o, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(bundleID)", isDirectory: true)
    }

    public static var databaseURL: URL { dataDirectory.appendingPathComponent("totododo.sqlite") }
    public static var tokenURL: URL { dataDirectory.appendingPathComponent("mcp-token") }
    public static var serverInfoURL: URL { dataDirectory.appendingPathComponent("mcp-server.json") }

    public static func ensureDataDirectory() throws {
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
}

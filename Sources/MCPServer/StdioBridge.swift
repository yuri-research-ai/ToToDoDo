import AppKit
import Core
import Foundation

/// `ToToDoDo mcp-stdio`: newline-delimited JSON-RPC on stdin/stdout, forwarded to
/// the running app's HTTP endpoint. Reads the token from the app's data directory
/// itself, so client configs never contain it. Starts the app if it isn't running.
public enum StdioBridge {
    final class State: @unchecked Sendable {
        var session: String?
        var info: ServerInfo?
        var token: String?
        /// pid of the app this client last saw; a new pid means the tool list may have changed.
        var pid: Int32?
    }

    private static let outLock = NSLock()

    /// After an app restart (e.g. an update) tell the client to fetch tools and prompts again.
    static func watchRestarts(_ st: State) {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler {
            guard let info = ServerInfo.read(from: AppPaths.serverInfoURL), alive(info) else { return }
            outLock.lock()
            let old = st.pid
            if old == nil { st.pid = info.pid }
            outLock.unlock()
            guard let old, old != info.pid else { return }
            outLock.lock(); st.pid = info.pid; outLock.unlock()
            log("app restarted: asking the client to reload tools")
            write(Data(#"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#.utf8))
            write(Data(#"{"jsonrpc":"2.0","method":"notifications/prompts/list_changed"}"#.utf8))
        }
        t.resume()
        watcher = t
    }

    nonisolated(unsafe) private static var watcher: DispatchSourceTimer?

    public static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let st = State()
        let env = ProcessInfo.processInfo.environment
        let agent = env["TOTODODO_AGENT"]
        let trace = env["TOTODODO_TRACE"]
        let run = env["TOTODODO_RUN"]
        log("bridge started")
        watchRestarts(st)

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let id = (try? JSONValue.parse(trimmed))?["id"]
            do {
                try ensureServer(st)
                let (status, body, sid) = try post(st, body: Data(trimmed.utf8), agent: agent, trace: trace, run: run)
                if let sid { st.session = sid }
                if status == 401 {
                    // Token rotated: reload and retry once.
                    st.token = nil
                    try ensureServer(st)
                    let (s2, b2, sid2) = try post(st, body: Data(trimmed.utf8), agent: agent, trace: trace, run: run)
                    if let sid2 { st.session = sid2 }
                    emit(status: s2, body: b2, id: id)
                } else {
                    emit(status: status, body: body, id: id)
                }
            } catch {
                log("error: \(error)")
                st.info = nil
                if let id { write(MCPServer.error(id, -32000, "ToToDoDo is not reachable: \(error)").encoded()) }
            }
        }
        log("stdin closed")
        exit(0)
    }

    static func emit(status: Int, body: Data, id: JSONValue?) {
        if status == 202 || body.isEmpty { return }
        if status == 200 {
            write(body)
        } else if let id {
            write(MCPServer.error(id, -32000, "ToToDoDo HTTP \(status): \(String(decoding: body.prefix(200), as: UTF8.self))").encoded())
        }
    }

    static func write(_ d: Data) {
        // One message per line: the HTTP body is compact JSON already, but be safe.
        var s = String(decoding: d, as: UTF8.self)
        s = s.replacingOccurrences(of: "\n", with: "")
        outLock.lock()
        defer { outLock.unlock() }
        FileHandle.standardOutput.write(Data((s + "\n").utf8))
    }

    static func log(_ s: String) {
        FileHandle.standardError.write(Data("[totododo mcp-stdio] \(s)\n".utf8))
    }

    static func ensureServer(_ st: State) throws {
        if st.token == nil {
            guard let t = try? String(contentsOf: AppPaths.tokenURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else {
                launchApp()
                try waitFor { (try? String(contentsOf: AppPaths.tokenURL, encoding: .utf8)) != nil }
                return try ensureServer(st)
            }
            st.token = t
        }
        if let info = st.info, alive(info) { return }
        if let info = ServerInfo.read(from: AppPaths.serverInfoURL), alive(info) {
            st.info = info
            return
        }
        launchApp()
        try waitFor {
            if let info = ServerInfo.read(from: AppPaths.serverInfoURL), alive(info) { st.info = info; return true }
            return false
        }
    }

    static func alive(_ info: ServerInfo) -> Bool { kill(info.pid, 0) == 0 }

    static func launchApp() {
        // An app started by LaunchServices would not see a TOTODODO_DATA_DIR override
        // and would come up with different data; only wait in that case.
        if ProcessInfo.processInfo.environment["TOTODODO_DATA_DIR"] != nil {
            log("TOTODODO_DATA_DIR is set: not starting the app, waiting for a running one")
            return
        }
        log("starting ToToDoDo")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", "-b", AppPaths.bundleID]
        try? p.run()
        p.waitUntilExit()
    }

    static func waitFor(_ cond: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if cond() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw ToolError("timed out waiting for the app to start")
    }

    static func post(_ st: State, body: Data, agent: String?, trace: String?, run: String?) throws -> (Int, Data, String?) {
        guard let info = st.info, let token = st.token else { throw ToolError("not connected") }
        var req = URLRequest(url: URL(string: info.url)!, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let s = st.session { req.setValue(s, forHTTPHeaderField: "Mcp-Session-Id") }
        if let agent { req.setValue(agent, forHTTPHeaderField: "X-Totododo-Agent") }
        if let trace { req.setValue(trace, forHTTPHeaderField: "X-Totododo-Trace") }
        if let run { req.setValue(run, forHTTPHeaderField: "X-Totododo-Run") }

        final class Box: @unchecked Sendable { var result: (Int, Data, String?)?; var error: Error? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err { box.error = err } else if let h = resp as? HTTPURLResponse {
                box.result = (h.statusCode, data ?? Data(), h.value(forHTTPHeaderField: "Mcp-Session-Id"))
            }
            sem.signal()
        }.resume()
        sem.wait()
        if let e = box.error { throw e }
        guard let r = box.result else { throw ToolError("no response") }
        return r
    }
}

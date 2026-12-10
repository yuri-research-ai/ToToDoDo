import Foundation
import Testing
@testable import Core

@Suite struct LogTests {
    func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("totododo-log-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func lines(_ url: URL) -> [[String: Any]] {
        let s = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return s.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    @Test func writesStructuredJSONL() {
        let dir = tempDir()
        let log = Log(config: .init(directory: dir, mirrorToOSLog: false))
        log.info(.mcp, "call \"x\"\nnext", ["tool": "upsert_task", "ms": 12, "ok": true], trace: "abc")
        log.flush()
        let l = lines(dir.appendingPathComponent("app.jsonl"))
        #expect(l.count == 1)
        #expect(l[0]["cat"] as? String == "mcp")
        #expect(l[0]["level"] as? String == "info")
        #expect(l[0]["msg"] as? String == "call \"x\"\nnext")
        #expect(l[0]["trace_id"] as? String == "abc")
        #expect(l[0]["tool"] as? String == "upsert_task")
        #expect(l[0]["ms"] as? Int == 12)
        #expect(l[0]["ok"] as? Bool == true)
    }

    @Test func masksSecretsAndAuthorization() throws {
        let dir = tempDir()
        let log = Log(config: .init(directory: dir, mirrorToOSLog: false))
        let token = "tok_0123456789abcdef"
        log.registerSecret(token)
        log.info(.mcp, "header Bearer \(token)", [
            "Authorization": .string("Bearer \(token)"),
            "body": .string("{\"t\":\"\(token)\"}"),
            "raw": .json("{\"x\":\"\(token)\"}"),
        ])
        log.info(.mcp, "other Bearer abc.def-ghi here")
        log.flush()
        let text = try String(contentsOf: dir.appendingPathComponent("app.jsonl"), encoding: .utf8)
        #expect(!text.contains(token))
        #expect(!text.contains("abc.def-ghi"))
        #expect(text.contains("\"Authorization\":\"***\""))
    }

    @Test func respectsLevel() {
        let dir = tempDir()
        let log = Log(config: .init(directory: dir, mirrorToOSLog: false))
        log.level = .info
        log.debug(.ui, "hidden")
        log.info(.ui, "shown")
        log.flush()
        let l = lines(dir.appendingPathComponent("app.jsonl"))
        #expect(l.map { $0["msg"] as? String } == ["shown"])
    }

    @Test func rotatesBySize() {
        let dir = tempDir()
        let log = Log(config: .init(directory: dir, maxFileBytes: 400, keepRotated: 2, mirrorToOSLog: false))
        for i in 0..<40 { log.info(.db, "line \(i) with some padding to grow the file") }
        log.flush()
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("app.1.jsonl").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("app.2.jsonl").path))
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("app.3.jsonl").path))
        let size = (try? fm.attributesOfItem(atPath: dir.appendingPathComponent("app.jsonl").path)[.size] as? Int) ?? 0
        #expect(size <= 400)
    }

    @Test func agentRunLogMasks() throws {
        let dir = tempDir()
        let log = Log(config: .init(directory: dir, mirrorToOSLog: false))
        log.registerSecret("supersecretvalue")
        let w = log.agentRunWriter(runID: "r1")
        w.write(stream: "stdout", line: "{\"k\":\"supersecretvalue\"}")
        w.close()
        let text = try String(contentsOf: dir.appendingPathComponent("agent-runs/r1.jsonl"), encoding: .utf8)
        #expect(text.contains("stdout"))
        #expect(!text.contains("supersecretvalue"))
    }
}

@Suite struct ULIDTests {
    @Test func formatAndOrder() {
        let ids = (0..<1000).map { _ in ULID.make() }
        #expect(ids.allSatisfy { $0.count == 26 })
        #expect(ids == ids.sorted())
        #expect(Set(ids).count == ids.count)
    }
}

@Suite struct TestLogIsolationTests {
    @Test func testsNeverWriteTheAppLog() {
        let real = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ToToDoDo").path
        #expect(Log.Config.isTestRun)
        #expect(!Log.shared.directory.path.hasPrefix(real))
    }
}

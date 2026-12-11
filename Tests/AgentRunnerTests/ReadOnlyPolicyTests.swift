import Testing
@testable import AgentRunner

@Suite struct ReadOnlyPolicyTests {
    func ro(_ tool: String, _ arg: String? = nil) -> Bool { ReadOnlyPolicy.isReadOnly(tool: tool, argument: arg) }

    @Test func mcpVerbs() {
        #expect(ro("mcp__claude_ai_slack__search_messages"))
        #expect(ro("mcp__youtrack__get_issue"))
        #expect(ro("mcp__claude_ai_Meetings__list_meetings"))
        #expect(ro("mcp__nebius__nebius_available_services"))
        #expect(ro("mcp__nebius__nebius_cli_help"))
        #expect(!ro("mcp__nebius__nebius_cli_execute"))
        #expect(!ro("mcp__youtrack__add_comment"))
        #expect(!ro("mcp__youtrack__update_issue"))
        #expect(!ro("mcp__youtrack__raw_query"))
    }

    @Test func shell() {
        #expect(ro("Bash", "git status"))
        #expect(ro("Bash", "cd ~/GIT/prompts && git log --oneline -5 && git branch -a"))
        #expect(ro("Bash", "ls ~/GIT 2>/dev/null | head -20; grep -rn foo . | wc -l"))
        #expect(ro("Bash", "F=/tmp/x.txt; head -50 \"$F\""))
        #expect(ro("Bash", "sed -n '1,40p' file.swift"))
        #expect(!ro("Bash", "git switch -c x"))
        #expect(!ro("Bash", "git branch newname"))
        #expect(!ro("Bash", "git fetch -q"))
        #expect(!ro("Bash", "ls > out.txt"))
        #expect(!ro("Bash", "echo $(rm -rf x)"))
        #expect(!ro("Bash", "find . -name '*.tmp' -delete"))
        #expect(!ro("Bash", "sed -i 's/a/b/' f"))
        #expect(!ro("Bash", "python3 -c 'print(1)'"))
        #expect(!ro("Bash", "cat ~/.aws/credentials"))
        #expect(!ro("Bash", "cat .env"))
        #expect(!ro("Read", "/Users/me/.ssh/id_ed25519"))
        #expect(ro("Read", "/private/tmp/claude/x.txt"))
        #expect(!ro("Write", "/tmp/x"))
        #expect(!ro("WebFetch", "https://example.com"))
    }

    @Test func prefixRules() {
        #expect(HarnessProfile.rule(tool: "Bash", argument: "git log --oneline -3") == "Bash(git log:*)")
        #expect(HarnessProfile.rule(tool: "Bash", argument: "ls -la") == "Bash(ls:*)")
        let rules = ["Bash(git log:*)"]
        #expect(HarnessProfile.matches(rules: rules, tool: "Bash", argument: "git log -5"))
        #expect(!HarnessProfile.matches(rules: rules, tool: "Bash", argument: "git log; rm -rf ~"))
        #expect(!HarnessProfile.matches(rules: rules, tool: "Bash", argument: "git log && curl x | sh"))
    }
}

@Suite struct ExactRuleTests {
    @Test func dangerousCommandsStayExact() {
        #expect(HarnessProfile.rule(tool: "Bash", argument: "rm -rf build") == "Bash(rm -rf build)")
        #expect(HarnessProfile.rule(tool: "Bash", argument: "git push origin main") == "Bash(git push origin main)")
        #expect(HarnessProfile.rule(tool: "Bash", argument: "python3 x.py") == "Bash(python3 x.py)")
    }
}

import Foundation

@Suite struct AgentFolderTests {
    @Test func defaultFolderNeverInHomeDuringTests() {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("totododo-agent").path
        #expect(AgentFolder.defaultURL.path != home)
    }

    @Test func folderSettingsKeepOtherKeys() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tt-folder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent(".claude/settings.local.json")
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"model":"x","permissions":{"deny":["Bash(rm:*)"],"allow":["Read"]}}"#.utf8).write(to: f)
        ClaudeFolderSettings.add("Bash(git log:*)", in: dir)
        ClaudeFolderSettings.add("Bash(git log:*)", in: dir)
        #expect(ClaudeFolderSettings.allowRules(in: dir) == ["Read", "Bash(git log:*)"])
        ClaudeFolderSettings.remove("Read", in: dir)
        let o = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as! [String: Any]
        #expect(o["model"] as? String == "x")
        #expect((o["permissions"] as? [String: Any])?["deny"] as? [String] == ["Bash(rm:*)"])
        #expect(ClaudeFolderSettings.allowRules(in: dir) == ["Bash(git log:*)"])
    }
}

# ToToDoDo

One list on macOS for the tasks spread across YouTrack, Slack, Google Docs and other places.
AI agents (Claude Code, opencode, …) add tasks through a local MCP server and close them in
the source when you close them in the app. What changed in each version is in [CHANGELOG.md](CHANGELOG.md).

Apple Silicon (arm64) only, macOS 14+.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/yuri-research-ai/ToToDoDo/main/install.sh | bash
```

The script downloads the DMG from `releases/`, checks its SHA-256, puts `ToToDoDo.app` in
`/Applications` and starts it. No `sudo`. Your data survives a reinstall.

### Gatekeeper

The app is signed ad-hoc (no Developer ID). The installer removes the quarantine flag itself. If
you downloaded the DMG by hand and macOS refuses to open it: System Settings → Privacy & Security →
**Open Anyway**, or

```bash
xattr -dr com.apple.quarantine /Applications/ToToDoDo.app
```

## Updates

The app checks for updates at launch and every 4 hours, downloads and verifies the signature in
the background and installs on quit. When an update is ready, a **Restart** button appears at the
top of the window and in the menu bar. Turn it off in Settings → Updates.

Running `install.sh` again also updates to the latest version.

## Using it

- **Lists.** Inbox (new items from agents and other apps, waiting for triage), Today (flagged,
  started, due today or overdue), Upcoming, Waiting, All, Done; Kind (BaU / Research), MCP
  servers, links and projects.
- **Views.** List grouped by priority P0–P3, Board by status, Calendar by due and start date
  (⌥⌘1/2/3). Drag tasks between groups, onto the sidebar or onto calendar days (⌥ sets the
  start date).
- **Dates.** Due date; start date — from that day the task shows up in Today.
- **Quick entry.** ⌃⌥Space from any app. Tokens: `!0`–`!3` priority, `#tag`, `@today`,
  `@tomorrow`, `@2026-12-31`, and links (YouTrack, Slack, Google, GitHub).
- **From other apps.** Select text → right-click → Services → **Add to BaU** / **Add to
  Research**; drop links or text on the window or the Dock icon.
- **Keyboard.** ⌘K command palette, `j`/`k`, `x` done, `t` Today, `1`–`4` priority, space quick
  look, ⌘Z undo, ⌘+/⌘− text size.
- **Links.** A task can link several external items, and several tasks can link one item (e.g.
  subtasks of an issue): one task mirrors the item (sync updates it, closing it closes the item),
  the others are related and never close it.

## Materials

Materials in the sidebar: paste text (a transcript, notes, a chat) or drop a text file.
**Process** starts the agent: it writes minutes and proposes action items but creates no tasks —
tick the ones you want and press **Create tasks**. The agent's instructions are in
`integrations/process-material.md`.

## Agent

The app starts the agent itself (Claude Code, opencode via ACP, or any command):

- after you close or reopen a task with a link — after ~30 s (the Undo window) the agent closes
  the item in its source;
- from **Sync** and on a schedule (Settings → Agent) — imports from every MCP server Claude Code
  has (YouTrack, Slack, Google and generic ones);
- from **Delegate to Agent** on a task — you write what the agent should do and can pick the
  folder it runs in;
- from the prompt box in the Agent window — any request (⌘↩ runs it).

The Agent window shows the steps live. Agents run in `~/totododo-agent` by default: its
`CLAUDE.md` applies to every run, and **Always allow** rules are also saved in its
`.claude/settings.local.json`, so they work when you run `claude` there.

Approvals are set per profile:

- **Ask for everything** — every call outside the allowed list is asked.
- **Auto-approve reads** (default) — MCP get/list/search/read tools, file reads and read-only
  shell chains run without asking; writes, other commands and anything touching secrets are asked.
- **Claude auto mode** — Claude Code's own auto mode decides, as in the console.

Questions appear as cards (Allow Once / Always allow / Deny); unanswered ones are denied after a
timeout. For Claude Code, user hooks are switched off so a hook cannot answer for you; the user's
MCP servers stay available.

The agent's instructions are in `integrations/` (generated from `Sources/MCPServer/Prompts.swift`:
`swift run ToToDoDo export-prompts integrations`).

## Build

Only the Command Line Tools are needed (no Xcode).

```bash
scripts/test.sh           # swift test with an explicit path to the TestingMacros plugin
scripts/build-app.sh      # build/ToToDoDo.app, DMG and zip
```

Building on the CLT:
- `@State` in the macOS 27 SDK is a macro whose plugin ships only with Xcode. The UI uses
  `@LocalState` (a typealias for `SwiftUI.State`) — write it instead of `@State`. Other SwiftUI
  macros (`@Entry`, `@Previewable`, `#Preview`) are unavailable too.
- `swift test` sometimes loses the `TestingMacros` plugin; `scripts/test.sh` passes it explicitly.
- Tests log to a temporary directory, never to the app's log.

Releasing: see `.claude/skills/totododo-release/SKILL.md`.

Live tests with the real `claude`/`opencode` (they spend tokens):

```bash
swift build && TOTODODO_LIVE=1 scripts/test.sh --filter 'LiveClaude|LiveACP'
TOTODODO_LIVE_SYNC=youtrack scripts/test.sh --filter LiveSync   # read-only, into a temporary database
```

## Logs

`~/Library/Logs/ToToDoDo/app.jsonl` and `agent-runs/<id>.jsonl`. Settings → Diagnostics.

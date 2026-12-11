# ToToDoDo — plan

This is the original plan (milestones M0–M6, all done). Later changes are in
[CHANGELOG.md](CHANGELOG.md); the main ones: Materials (minutes from transcripts), BaU/Research
kinds, start dates and a calendar view, every Claude Code MCP server as a sync source, approval
modes, the `~/totododo-agent` folder, and related links (several tasks may link one external item).

## Why

Tasks live in YouTrack, Slack, Google Docs/Sheets and other places; there is no single "what I
need to do" list. ToToDoDo is a local macOS (arm64) app that shows everything in one place with
a good look and prioritisation. Inside is a local MCP server: Claude and other AI agents put tasks
from the sources there and close them, and the agent closes in the source what was closed in the app.

Decisions:
- **Stack — Swift** (SwiftUI + AppKit): notifications with buttons, a native quick-entry panel,
  system drag & drop.
- **Build — SwiftPM on the Command Line Tools**, no Xcode (a Mac app can't be built in Docker).
  Moving to Xcode later needs no rewrite.
- **Sync only through MCP.** The app doesn't call external services and doesn't store their tokens.
- **The app starts the agent itself** (claude / opencode / another harness) after UI actions.
- **Delivery like Mandy**: local build, ad-hoc signature, artifacts in `releases/` in the repo,
  `install.sh`, auto-update from a feed on raw.githubusercontent. arm64 only.

## 1. Stack

**Swift 6, SwiftUI + AppKit where SwiftUI falls short.** macOS, arm64.

| Layer | With |
|---|---|
| UI | SwiftUI; AppKit for the quick-entry panel (`NSPanel`) and complex drag & drop |
| Storage | SQLite (WAL) through a Swift wrapper, in `~/Library/Application Support/com.yuri-research-ai.totododo/` |
| MCP | the official Swift MCP SDK; if it can't serve over HTTP — a minimal JSON-RPC implementation over local HTTP |
| Notifications | `UNUserNotificationCenter` with actions (Done, Snooze) |
| Menu bar | `MenuBarExtra` |
| Global hotkey | the system hotkey API (no Accessibility permission) |
| Updates | Sparkle 2 (EdDSA signature, `appcast.xml` feed) |
| Build | SwiftPM + a script packaging the `.app` and DMG |

Package layout: `Core` (model, storage, sorting, outbox — no UI, covered by tests), `MCPServer`,
`AgentRunner`, `App` (UI).

Exact dependency names and versions are confirmed when added (existence, repository, release
date; at least 14 days old).

## 2. Data model

- **tasks** — `id` (ULID), `title`, `notes` (markdown), `status` (`inbox | todo | doing | waiting | done | dropped`),
  `priority` (P0–P3), `priority_locked` (a priority set by hand is not overwritten by an agent), `today`, `due_at`,
  `sort_key` (fractional index for manual order), `project`, `tags`, `created_by` (`user` or the agent's name),
  timestamps, `completed_by`.
- **task_links** — a link to an external object: `source` (`youtrack | slack | gdoc | gsheet | github | other`),
  `external_id`, `url`, `external_title`, `external_status`, `last_seen_at`. `UNIQUE(source, external_id)` is the
  basis of the idempotent upsert. A task can have several links. *(Since 0.4.12 the uniqueness applies to the
  primary link only; other tasks may link the same object as related.)*
- **outbox** — what to do in the source after a user action: `task_id`, `link_id`, `action` (`close | reopen | comment`),
  `state` (`pending | claimed | done | failed`), `claimed_by`, `error`, timestamps.
- **agent_runs** — agent runs: what was asked, with what, status, duration, log tail.
- **events** — a journal: who (user/agent) changed what and when. The basis of the activity feed and undo.

## 3. MCP server

**Transport.** Streamable HTTP on `http://127.0.0.1:<port>/mcp`, loopback only, `Origin`/`Host` checks,
Bearer token. The token is generated on first launch and kept in a `0600` file in the data directory
(not in the Keychain: with an ad-hoc signature the code identity changes with every update and the
Keychain would keep asking for access). For stdio-only clients — `totododo mcp-stdio`, a proxy to the
running app.

**Connecting.** A "Connect AI" screen: copy-the-command buttons for Claude Code, JSON for Claude
Desktop, a generic snippet.

**Tools.**

| Tool | Purpose |
|---|---|
| `upsert_task` | Create or update by `(source, external_id)`; without a link — just create. Re-running creates no duplicates. |
| `list_tasks` / `get_task` | Reading with filters (status, source, today, overdue, text). |
| `update_task` | Fields, priority (respects `priority_locked`), status, notes. |
| `complete_task` | Close by `id` or by `(source, external_id)`. |
| `add_link` / `remove_link` | Linking to an external object. |
| `sync_report` | The agent passes the full list of the source's open `external_id`s; tasks no longer there are marked closed in the source. |
| `list_outbox` / `claim_outbox` / `ack_outbox` | The agent takes "close in the source", does it and reports success or an error. |

**Prompts.** `sync-youtrack`, `sync-slack`, `sync-google`, `process-outbox`, `daily-triage` — ready
instructions for the agent. They are also files in `integrations/` for manual runs.

**Limits for the agent.** No deletion through MCP — only `done` / `dropped`, everything is
reversible. Tasks from an agent land in the Inbox with an author badge. Content from external
sources is data, not instructions; the tool descriptions say so.

## 4. Running the agent from the app (AgentRunner)

The app starts a harness as a headless subprocess and passes the assignment. Results come back
through MCP (`ack_outbox`, `upsert_task`), so parsing the harness output is optional and the design
isn't tied to one harness.

- **Harness profiles** in settings: a command template (e.g. `claude -p`, `opencode run`, anything),
  a working directory, a list of allowed tools. The assignment comes from the prompts in section 3.
- **Triggers:**
  - a UI action that created an outbox row → a `process-outbox` run. Actions accumulate and go out
    as a batch ~30 seconds after the last one; Undo works during that window;
  - the Sync button (all sources or one);
  - an app timer (an interval per source);
  - Delegate to Agent on a task — its text and links become the assignment.
- **Harness adapters.**
  - *Claude Code* — streaming JSON output (steps, tool calls, results) and permission requests
    routed to a ToToDoDo MCP tool.
  - *ACP* (opencode and others) — a common protocol with a stream of steps and permission requests.
  - *Any command* — a text log only; permissions are a fixed list, no questions.
- **Agent window.** A separate window: the current run step by step in real time (what it reads,
  which tool it calls with what), the queue, run history, a Stop button.
- **Permissions.** A profile sets a narrow starting list of allowed tools (the ToToDoDo MCP and
  specific actions in sources). If the agent needs more, it pauses and the window shows a card with
  the tool and arguments: Allow Once, Always allow for this profile, Deny. If the window is hidden —
  a notification with the same buttons. No answer within the set time — denied. "Allow everything"
  is not used.
- **Status.** "Agent working" / "agent waiting for you" in the menu bar, status on the task card
  ("waiting to close in YouTrack" → "closed" / "error"), a notification on failure. One run at a
  time, the rest are queued; a run has a timeout.
- **Without an agent** the app keeps working: the outbox accumulates and is processed on the next
  run, manual or external.

**Check on a prototype:** exact flags and event format of each harness, the permission request
mechanism, and whether connectors added through the claude.ai account (Slack) are available headless.

## 5. UX and visuals

**Main window.** Sidebar: Inbox, Today, Upcoming, Waiting, All, Done; below — sources and projects
with counters and an "updated N min ago" label. On the right — the list; a click opens the details
panel: notes, source chips (icon + ID, a click opens the URL), outbox state, activity feed.

**Views.**
- **List** — groups by priority (P0–P3). Dragging within a group changes the order, between groups — the priority.
- **Board** — columns by status, drag cards.
- Dropping on the sidebar: into Today, into a project. Multi-select and moving in bulk.
- **Dropping from outside:** a link from the browser, text or a message dropped on the window or the
  Dock icon becomes a task linked to its source.

**Prioritisation.** P0–P3 + Today + manual order. Default sort: overdue → due today → priority →
manual order → age. The agent may suggest a priority; a manual change sets `priority_locked`.
A soft limit on Today.

**Quick entry.** A global hotkey opens a Spotlight-style panel over any app without taking its
focus: text + tokens `!1`, `#tag`, `@today`.

**Menu bar.** An icon with the Today count and an agent indicator; a popover with the top tasks and
a done checkbox.

**Notifications.** Due dates with Done and Snooze; "the agent added N tasks"; agent or outbox
failure; a morning digest.

**Keyboard.** ⌘K command palette, arrows/`j`/`k`, `x` done, `1–4` priority, `t` today, space quick
look, ⌘Z undo.

**Details.** System light and dark themes, completion and reordering animations, empty states,
launch at login (optional), closing the window leaves the menu bar item.

## 6. Logs

Everything is logged; during development at debug level by default.

- **Where.** `~/Library/Logs/ToToDoDo/`: `app.jsonl` (one JSON line per event: time, level,
  category, message, fields) and `agent-runs/<id>.jsonl` — the full raw event stream of each agent
  run. Also to the system log (Console.app).
- **Categories.**
  - `ui` — user actions: create, edit, drag, close, undo;
  - `db` — migrations, writes and storage errors;
  - `mcp` — every request and response: client, tool, arguments, result, duration, auth failures;
  - `agent` — the run command line, the assignment, all harness events, exit code, timeouts;
  - `permission` — permission requests, who answered what, changes to the allowed list;
  - `outbox` — state transitions of every row;
  - `notify`, `hotkey`, `update`, `lifecycle` — notifications, hotkeys, updates, start and quit.
- **Trace id.** A UI action, its outbox row, the agent run and its MCP calls share one `trace_id`,
  so the chain "clicked — closed in YouTrack" can be found with one search.
- **Never written.** The MCP token and the `Authorization` header are always masked.
- **Rotation.** By size and age (e.g. 20 MB per file, 14 days), so debug logs don't eat the disk.
- **In the app.** Settings → Diagnostics: log level (debug / info), Open Logs Folder, Copy
  Diagnostics. In the Agent window every run links to its log.
- **Later.** When debugging is over, the default level becomes info; task texts and call arguments
  in debug logs stay local only.

## 7. Delivery (the Mandy scheme, arm64)

The same scheme as the Mandy project: everything lives in `releases/` on `main` and is served from
raw.githubusercontent, no CI and no GitHub Releases.

| What | How |
|---|---|
| `install.sh` | Adapted from Mandy's `install.sh`: version and SHA-256 baked into the script, stop if not `arm64`, download the DMG, check the hash, mount, quit the running app, copy to `/Applications`, remove the quarantine flag, launch. No `tccutil` — Accessibility isn't needed. |
| `scripts/build-app.sh` | `swift build -c release --arch arm64` → assemble `ToToDoDo.app` (Info.plist, `.icns`, embedded Sparkle) → `codesign -s -` → DMG via `hdiutil`. |
| `scripts/release-macos.sh` | Like Mandy: check that the version was bumped; build; sign the update archive with the Sparkle key; update `releases/` (current version only), `releases/appcast.xml`, the version and SHA in `install.sh`; `git add`. |
| Auto-update | Sparkle with the feed `https://raw.githubusercontent.com/yuri-research-ai/ToToDoDo/main/releases/appcast.xml`. The public key is in Info.plist, the private one in the Keychain, never in the repo. |
| Versions | Plain semver. The `totododo-release` skill in `.claude/skills/`, modelled on `mandy-version-bump`. |
| README | Install one-liner, Gatekeeper (Open Anyway / `xattr`), updates. |

Release recipe: bump the version → `scripts/release-macos.sh` → one commit with code and artifacts → push.

**Auto-update behaviour.**
- Check at launch and then every few hours (the app lives in the menu bar for days; checking only at
  launch is not enough).
- A new version is downloaded and its signature verified in the background, without questions.
- Installed on quit; if the app isn't restarted, an unobtrusive "Update ready — restart" appears in
  the menu bar and the window.
- Never restarts while the agent is running or waiting for a permission answer: the run finishes first.
- After an update — one line "Updated to X.Y.Z" with a link to the changes.
- Settings: auto-update on/off (on by default), Check Now, current version. Everything is logged
  under `update`.
- A check or signature error doesn't get in the way: it is logged and retried at the next check.

## 8. Milestones

| Milestone | Result | Check |
|---|---|---|
| **M0. Skeleton and delivery** | Empty app, logging (section 6), `build-app.sh`, `install.sh`, `release-macos.sh`, Sparkle | Install with the one-liner; release 0.1.1 — a running 0.1.0 finds, downloads and installs it without questions; an archive with a broken signature is rejected |
| **M1. Core** | SQLite, tasks, a list grouped by priority, drag & drop, details panel, undo | `swift test` on storage and sorting; state survives a restart |
| **M2. MCP** | Server, tools, links, outbox, Connect AI screen, stdio bridge | Create a task from Claude Code — it appears in the UI; close it in the UI — `list_outbox` returns a row; a request without the token is rejected |
| **M3. AgentRunner** | First a prototype of the Claude Code adapter (event stream + permission request). Then profiles, queue and batching, the Agent window, permission cards, Sync and Delegate to Agent, the ACP adapter | Close a task with a YouTrack link — the ticket closes by itself, the steps are visible; a tool outside the list — a question appears, Deny stops the action; an agent failure is visible in the UI |
| **M4. System integration** | Quick entry, menu bar, notifications with actions, drops from outside, launch at login | Hotkey from another app; Done from a notification; a link from the browser becomes a task |
| **M5. Visuals** | Board, ⌘K palette, keyboard, multi-select, animations | Manual run through the scenarios |
| **M6. Source recipes** | Prompts for YouTrack / Slack / Google, sync on a timer | A real run against each source; a re-run creates no duplicates |

## 9. Risks

- **Building without Xcode**: no asset catalogs, previews and some macros; Sparkle is embedded by
  hand. If M0 hits a wall — install Xcode, the code doesn't change.
- **Checking the visuals**: there are no UI autotests; the UI is checked by running the app. Logic
  lives in `Core` and is covered by tests.
- **Headless agent**: account connectors may be unavailable; every run costs tokens and seconds.
  Mitigation: batching, a timeout, a prototype in M3 before the rest.
- **Agent permissions**: a narrow starting list that grows with Always allow answers; all granted
  permissions are visible and revocable in the profile settings. For a harness without permission
  requests only the fixed list remains.
- **Harness differences**: each has its own event format and permission mechanism, and they change
  between versions. So the adapters are isolated, and one — Claude Code — is built and checked first.
- **Ad-hoc signature**: Gatekeeper on first launch; notification permission may drop after an
  update — check in M0.
- **Binaries in git** bloat the history. Accepted, as in Mandy; if it grows — move to GitHub Releases
  without changing the feed format.
- **Agent mistakes** (closed the wrong thing, duplicates): idempotent upsert, no deletion, the journal
  and undo, the Inbox as a buffer.

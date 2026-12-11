# Changelog

## 0.4.12

- Several tasks can link the same external item (e.g. a decomposition of one YouTrack issue). One task mirrors it (primary: sync updates it, closing it closes the issue); the others are related and are never synced or closed in the source. No more "link belongs to task" conflicts.
- MCP links report `role` (primary / related).

## 0.4.11

- Agent folder `~/totododo-agent` is the default working directory (instead of a hidden empty folder). Its CLAUDE.md applies to every run.
- "Always allow" rules of Claude Code profiles are also saved in `~/totododo-agent/.claude/settings.local.json` (Revoke removes them), so they work when you run `claude` there too. Existing rules are copied once.

## 0.4.10

- Sources in the inspector: the issue title is a link, an "Open in …" button, and Copy Link / Copy ID in the context menu.
- The YouTrack address is picked up from the YouTrack MCP server config (scheme and host of its URL only), so issue links open without setup.
- Tests log to a temporary directory instead of the app's log.

## 0.4.9

- Fewer approval questions. Profile setting "Approvals": Ask for everything / Auto-approve reads (new default) / Claude auto mode (like the console).
- Auto-approve reads: MCP get/list/search/read tools, file reads and read-only shell chains (ls, grep, git log/status/diff…) run without asking; writes, other commands and anything touching secrets are still asked.
- "Always allow" for a shell command saves its prefix (`Bash(git log:*)`); prefix rules never match chained commands; destructive commands and interpreters stay exact.

## 0.4.8

- Calendar view (⌥⌘3): month grid with due and start days, a "No date" column; drop a task on a day to set its due date, with ⌥ its start date.
- Start date: from that day the task is in Today. Set it in the inspector or via MCP (`start`); Upcoming and the morning digest count it.
- Single-key shortcuts (j/k/x/t/1–4/space) no longer fire while typing in a text field or the notes.

## 0.4.7

- MCP bridge: after the app restarts (e.g. an update) it sends tools/list_changed and prompts/list_changed, so connected clients pick up new tool fields such as `kind` without reconnecting.

## 0.4.6

- Task kinds: BaU and Research. Sidebar "Kind" section (drop tasks there to move them), a Kind switch in the inspector, a Research badge in lists. Existing tasks are BaU.
- Services: "Add to BaU (ToToDoDo)" and "Add to Research (ToToDoDo)" for selected text in any app (right-click → Services).
- MCP: `kind` on upsert_task / update_task / list_tasks.

## 0.4.5

- Agent working directory: Choose… in the profile settings, and a per-run folder (profile default, recent folders, Choose…) in Delegate to Agent.

## 0.4.4

- Delegate to Agent opens a prompt: say what the agent should do (⌘↩ to run; empty works from the task itself).
- Server list uses the profile's working directory, so local/project-scope MCP servers (claude mcp add -s local) show up when it is set.
- Update checks bypass the 5-minute CDN cache on the feed.

## 0.4.3

- Sources: servers that `claude mcp list` reports as “Not checked” (stdio servers outside a trusted folder, e.g. youtrack, nebius) are usable — they appear in Sync and can be scheduled.
- Zoomed text scales evenly in sidebars (titles no longer stay small while subtitles grow); shorter “synced …” labels.
- Agent window: run details in a smaller size.

## 0.4.2

- Sources: every MCP server available to the agent (from `claude mcp list`) is listed with its status and last sync; click one to see its tasks.
- Sync any server: YouTrack, Slack and Google use their recipes, every other server a generic “what is waiting for me” recipe (read-only, `mcp:<server>:<id>` links).
- Per-server sync schedule in Settings → Agent.
- `sync_report` for source `other` is scoped by an external id prefix.

## 0.4.1

- English interface.
- “Materials” is listed in the sidebar (under Done).
- Smaller text in the agent's step list.
- Minutes headings follow the material's language.

## 0.4.0

- «Материалы»: вставьте транскрипт встречи, заметки или переписку; по кнопке «Обработать» агент пишет минуты (кратко, решения, action items, открытые вопросы) и предлагает пункты. Задачи создаёте вы галочками, они ссылаются на материал.
- Размер текста: Вид → Крупнее (⌘+), Мельче (⌘−), Обычный размер (⌘0) — во всех окнах и в быстром вводе.

## 0.3.3

- MCP: `upsert_task`/`upsert_tasks` принимают `completed_at` — задачи, уже закрытые в источнике, импортируются с настоящей датой закрытия.

## 0.3.2

- Задачи YouTrack без ссылки: клик по чипу спрашивает адрес YouTrack и открывает задачу; ссылки начинают работать у всех задач.

## 0.3.1

- Плашки обновления и ошибок теперь вверху колонки со списком и не перекрывают сайдбар.

## 0.3.0

- Агент: Claude Code, opencode (ACP) или своя команда запускаются из приложения; окно «Агент» с шагами в реальном времени, очередью и историей.
- Разрешения: карточки и уведомления «Разрешить раз / Всегда / Запретить», список разрешённого в профиле.
- Закрытие задачи со ссылкой через ~30 с закрывает объект в источнике; ошибки видны на задаче.
- «Синхронизировать» и синхронизация по расписанию: YouTrack, Slack, Google Docs/Sheets; пакетный импорт.
- «Поручить агенту» на задаче.
- Быстрый ввод по ⌃⌥Space из любого приложения, напоминания о сроках с кнопками, утренний дайджест.
- Ссылки и текст из других приложений: Dock, меню «Службы», перетаскивание в окно.
- Доска по статусам, палитра команд ⌘K, автозапуск при входе.

## 0.2.0

- Задачи: список с группами P0–P3, перетаскивание, «Сегодня», проекты, теги, сроки, панель деталей, отмена (⌘Z).
- Локальный MCP-сервер: создание и закрытие задач агентами, ссылки на источники, outbox «закрыть в источнике».
- Экран «Подключить AI» и мост `ToToDoDo mcp-stdio` для Claude Code, Claude Desktop и opencode.

## 0.1.0

- Каркас приложения: окно, менюбар, настройки обновлений и диагностики.
- Логи в `~/Library/Logs/ToToDoDo/`.
- Сборка, установка одной командой и автообновление через Sparkle.

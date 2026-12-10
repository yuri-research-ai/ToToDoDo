# ToToDoDo

Все задачи из YouTrack, Slack, Google Docs и других мест в одном списке на macOS.
AI-агенты (Claude Code, opencode, …) кладут задачи через локальный MCP-сервер и
закрывают их в источнике, когда вы закрываете их в приложении. Подробности — в [PLAN.md](PLAN.md).

Только Apple Silicon (arm64), macOS 14+.

## Установка

```bash
curl -fsSL https://raw.githubusercontent.com/yuri-research-ai/ToToDoDo/main/install.sh | bash
```

Скрипт скачивает DMG из `releases/`, сверяет SHA-256, кладёт `ToToDoDo.app` в
`/Applications` и запускает. `sudo` не нужен. Данные сохраняются при переустановке.

### Gatekeeper

Приложение подписано ad-hoc (без Developer ID). Установщик снимает карантин сам. Если
скачали DMG вручную и macOS не даёт открыть: System Settings → Privacy & Security →
**Open Anyway**, или

```bash
xattr -dr com.apple.quarantine /Applications/ToToDoDo.app
```

## Обновление

Приложение проверяет обновления при запуске и каждые 4 часа, скачивает и проверяет
подпись в фоне и ставит обновление при выходе. Если обновление готово, вверху окна и в
менюбаре есть кнопка «Перезапустить». Отключить: Настройки → Обновления.

Повторный запуск `install.sh` тоже обновляет до последней версии.

## Сборка

Нужны только Command Line Tools (Xcode не требуется).

```bash
scripts/test.sh           # swift test с явным путём к плагину TestingMacros
scripts/build-app.sh      # build/ToToDoDo.app, DMG и zip
```

Особенности сборки на CLT:
- `@State` в SDK macOS 27 — макрос, плагин которого есть только в Xcode. В UI используется
  `@LocalState` (typealias на `SwiftUI.State`) — пишите его вместо `@State`. Другие
  SwiftUI-макросы (`@Entry`, `@Previewable`, `#Preview`) тоже недоступны.
- `swift test` иногда теряет плагин `TestingMacros`; `scripts/test.sh` передаёт его явно.

Релиз — см. `.claude/skills/totododo-release/SKILL.md`.

## Логи

`~/Library/Logs/ToToDoDo/app.jsonl` и `agent-runs/<id>.jsonl`. Настройки → Диагностика.

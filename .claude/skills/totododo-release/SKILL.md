---
name: totododo-release
description: Bump ToToDoDo's semver, build, sign and stage a release in releases/ (DMG for install.sh, signed zip + appcast.xml for Sparkle). Use before committing or pushing a delivered change of ToToDoDo.
---

# ToToDoDo release

Version is plain semver `X.Y.Z` in the `VERSION` file. Patch for fixes, minor for
features. Never reuse a version that was already pushed.

## Where the version lives

- `VERSION` — edit by hand.
- `CHANGELOG.md` — add a `## X.Y.Z` section on top (the release script refuses without it).
- `install.sh` — `VERSION` and `SHA256` are written by the release script, not by hand.
- `Info.plist` gets the version from `VERSION` at build time (`Resources/Info.plist` has `__VERSION__`).

## Steps

1. Bump `VERSION`, add the CHANGELOG section.
2. `scripts/test.sh` — must pass.
3. `scripts/release-macos.sh`. It builds (`scripts/build-app.sh`), signs the update zip
   with the Sparkle EdDSA key from the login Keychain (account `totododo`; never export,
   read or print it), replaces the previous version in `releases/`, writes
   `releases/appcast.xml` and points `install.sh` at the new DMG. It runs `git add` on
   `releases/` and `install.sh`.
4. One commit with code, `VERSION`, `CHANGELOG.md`, `releases/` and `install.sh`, then push
   `main`. The feed is `https://raw.githubusercontent.com/yuri-research-ai/ToToDoDo/main/releases/appcast.xml`.

## Testing an update locally

```bash
TOTODODO_RELEASE_DIR=<dir>/releases TOTODODO_REPO_RAW=http://127.0.0.1:8765 \
  TOTODODO_SKIP_INSTALL_SH=1 scripts/release-macos.sh
(cd <dir> && python3 -m http.server 8765 --bind 127.0.0.1)
defaults write com.yuri-research-ai.totododo TotododoFeedURL http://127.0.0.1:8765/releases/appcast.xml
# run an older build, watch "cat":"update" in ~/Library/Logs/ToToDoDo/app.jsonl
defaults delete com.yuri-research-ai.totododo TotododoFeedURL
```

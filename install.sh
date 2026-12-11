#!/bin/bash
# Installs or updates ToToDoDo on macOS (Apple Silicon only).
#
#   curl -fsSL https://raw.githubusercontent.com/yuri-research-ai/ToToDoDo/main/install.sh | bash
#
# Downloads the DMG from the repository, checks its SHA-256, copies
# ToToDoDo.app into /Applications, strips the quarantine flag and launches it.
# No sudo. Tasks, settings and logs are kept.
#
# Environment overrides:
#   TOTODODO_INSTALL_DIR  where ToToDoDo.app goes (default /Applications)
#   TOTODODO_NO_LAUNCH=1  don't open ToToDoDo at the end
set -euo pipefail

# Written by scripts/release-macos.sh; do not edit by hand.
VERSION="0.4.10"
SHA256="f481e27fe38a8b539753790ce8c28dde204bce4708558d5743eab73be0e15b2d"

REPO_RAW="https://raw.githubusercontent.com/yuri-research-ai/ToToDoDo/main"
BUNDLE_ID="com.yuri-research-ai.totododo"
INSTALL_DIR="${TOTODODO_INSTALL_DIR:-/Applications}"
APP="$INSTALL_DIR/ToToDoDo.app"

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "ToToDoDo only supports macOS."
[ "$(uname -m)" = "arm64" ] || die "ToToDoDo is built for Apple Silicon (arm64) only; this Mac is $(uname -m)."

DMG_NAME="ToToDoDo_${VERSION}_arm64.dmg"
DMG_URL="$REPO_RAW/releases/$DMG_NAME"

[ -d "$INSTALL_DIR" ] || die "$INSTALL_DIR does not exist."
[ -w "$INSTALL_DIR" ] || die "$INSTALL_DIR is not writable. Set TOTODODO_INSTALL_DIR=\$HOME/Applications or fix the folder's permissions."

WORK="$(mktemp -d -t totododo-install)"
MOUNT="$WORK/mnt"
cleanup() {
  if [ -d "$MOUNT" ]; then hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

say "Downloading ToToDoDo $VERSION"
curl -fL --progress-bar -o "$WORK/$DMG_NAME" "$DMG_URL" \
  || die "Download failed: $DMG_URL"

say "Verifying checksum"
ACTUAL="$(shasum -a 256 "$WORK/$DMG_NAME" | cut -d' ' -f1)"
[ "$ACTUAL" = "$SHA256" ] || die "Checksum mismatch for $DMG_NAME. Expected $SHA256, got $ACTUAL. Not installing."

say "Mounting the disk image"
mkdir -p "$MOUNT"
hdiutil attach "$WORK/$DMG_NAME" -nobrowse -readonly -quiet -mountpoint "$MOUNT" \
  || die "Could not mount $DMG_NAME"
[ -d "$MOUNT/ToToDoDo.app" ] || die "ToToDoDo.app not found inside the disk image."

if [ -d "$APP" ]; then
  say "Quitting the running ToToDoDo"
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -qf "$APP/Contents/MacOS/ToToDoDo" || break
    sleep 1
  done
  pgrep -qf "$APP/Contents/MacOS/ToToDoDo" && die "ToToDoDo is still running (an agent run may be finishing). Quit it and run the installer again."
  rm -rf "$APP"
fi

say "Installing to $APP"
cp -R "$MOUNT/ToToDoDo.app" "$APP"
hdiutil detach "$MOUNT" -quiet
rmdir "$MOUNT" 2>/dev/null || true

# Files fetched with curl normally carry no quarantine flag, but a DMG that
# was opened in Finder before does. Harmless when there is nothing to remove.
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

say "Installed ToToDoDo $VERSION"
if [ "${TOTODODO_NO_LAUNCH:-}" != 1 ]; then
  open "$APP"
fi

cat <<EOF

Next:
  - Further updates install themselves (Settings > Updates).
  - Connect an AI agent: ToToDoDo > Подключить AI.
EOF

#!/bin/bash
# Builds ToToDoDo.app for Apple Silicon, signs it ad-hoc and packs a DMG (for
# install.sh) and a zip (for Sparkle updates) into build/.
#
#   scripts/build-app.sh            # version from VERSION
#   scripts/build-app.sh 0.1.1      # override (used by tests)
#
# Needs only the Command Line Tools: swift, codesign, hdiutil, ditto.
set -euo pipefail

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

[ "$(uname -m)" = "arm64" ] || die "Build on Apple Silicon (arm64)."
VERSION="${1:-$(tr -d '[:space:]' < VERSION)}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION must be semver X.Y.Z, got '$VERSION'."

OUT="$ROOT/build"
APP="$OUT/ToToDoDo.app"
DMG="$OUT/ToToDoDo_${VERSION}_arm64.dmg"
ZIP="$OUT/ToToDoDo_${VERSION}_arm64.zip"
# A separate scratch path keeps release builds from clobbering the debug/test cache.
SCRATCH="$ROOT/.build/app"
FRAMEWORK_SRC="$SCRATCH/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"

say "Compiling (release, arm64)"
swift build -c release --arch arm64 --scratch-path "$SCRATCH" --product ToToDoDo
BIN="$(swift build -c release --arch arm64 --scratch-path "$SCRATCH" --show-bin-path)"
[ -x "$BIN/ToToDoDo" ] || die "Executable not found in $BIN"
[ -d "$FRAMEWORK_SRC" ] || die "Sparkle.framework not found at $FRAMEWORK_SRC (run 'swift package resolve --scratch-path .build/app')."

say "Assembling ToToDoDo.app $VERSION"
rm -rf "$APP" "$DMG" "$ZIP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/ToToDoDo" "$APP/Contents/MacOS/ToToDoDo"
sed "s/__VERSION__/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# ditto keeps the framework's symlinks and Sparkle's own signature intact.
ditto "$FRAMEWORK_SRC" "$APP/Contents/Frameworks/Sparkle.framework"
# SwiftPM resource bundles, if any target declares resources.
for b in "$BIN"/*.bundle; do
  [ -e "$b" ] && ditto "$b" "$APP/Contents/Resources/$(basename "$b")"
done

say "Signing ad-hoc"
# Sparkle.framework keeps its upstream signature; only our code is signed here.
codesign --force --sign - --timestamp=none "$APP/Contents/MacOS/ToToDoDo"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP" || die "Signature verification failed."

say "Packing DMG"
STAGE="$(mktemp -d -t totododo-dmg)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/ToToDoDo.app"
ln -s /Applications "$STAGE/Applications"
# hdiutil occasionally fails with "Resource busy"; retry a few times.
for attempt in 1 2 3; do
  if hdiutil create -quiet -volname "ToToDoDo $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"; then break; fi
  [ "$attempt" = 3 ] && die "hdiutil create failed."
  sleep 2
done

say "Packing update archive"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

say "Done"
echo "  $APP"
echo "  $DMG"
echo "  $ZIP"

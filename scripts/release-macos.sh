#!/bin/bash
# Builds a ToToDoDo release and stages it in releases/.
#
#   scripts/release-macos.sh
#
# Run after bumping VERSION (see .claude/skills/totododo-release). It:
#   1. checks VERSION differs from the one install.sh points at;
#   2. builds the app, DMG and update zip (scripts/build-app.sh);
#   3. signs the zip with the Sparkle EdDSA key from the login Keychain
#      (account "totododo"; the key never leaves the Keychain);
#   4. replaces the previous version's files in releases/, writes
#      releases/appcast.xml and points install.sh at the new DMG.
# Nothing is committed: commit code, releases/ and install.sh together so the
# feed and install.sh at the branch head always name files that exist.
#
# Environment:
#   TOTODODO_RELEASE_DIR  where to stage (default releases/; tests use a temp dir)
#   TOTODODO_REPO_RAW     base URL written into the appcast
#   TOTODODO_SKIP_INSTALL_SH=1  leave install.sh alone
set -euo pipefail

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

REL="${TOTODODO_RELEASE_DIR:-$ROOT/releases}"
REPO_RAW="${TOTODODO_REPO_RAW:-https://raw.githubusercontent.com/yuri-research-ai/ToToDoDo/main}"
ACCOUNT="totododo"
SIGN_UPDATE="$ROOT/.build/app/artifacts/sparkle/Sparkle/bin/sign_update"

VERSION="$(tr -d '[:space:]' < VERSION)"
PREV="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' install.sh)"
[ -n "$PREV" ] || die "Could not read VERSION from install.sh."
if [ "${TOTODODO_SKIP_INSTALL_SH:-}" != 1 ]; then
  [ "$VERSION" != "$PREV" ] || die "Version $VERSION is already released. Bump VERSION first."
fi
grep -q "^## $VERSION" CHANGELOG.md || die "CHANGELOG.md has no '## $VERSION' section."

"$ROOT/scripts/build-app.sh" "$VERSION"
[ -x "$SIGN_UPDATE" ] || die "sign_update not found at $SIGN_UPDATE (run scripts/build-app.sh once)."

DMG="ToToDoDo_${VERSION}_arm64.dmg"
ZIP="ToToDoDo_${VERSION}_arm64.zip"

say "Signing the update archive"
SIG_ATTRS="$("$SIGN_UPDATE" --account "$ACCOUNT" "build/$ZIP")"
[[ "$SIG_ATTRS" == *'sparkle:edSignature="'* ]] || die "sign_update failed: $SIG_ATTRS"

mkdir -p "$REL"
say "Removing older versions from $REL"
for old in "$REL"/ToToDoDo_*_arm64.*; do
  [ -e "$old" ] || continue
  case "$(basename "$old")" in "$DMG"|"$ZIP") continue ;; esac
  if [ "$REL" = "$ROOT/releases" ]; then git rm -q --cached --ignore-unmatch "$old"; fi
  rm -f "$old"
done

say "Copying artifacts into $REL"
cp "build/$DMG" "$REL/$DMG"
cp "build/$ZIP" "$REL/$ZIP"

say "Writing appcast.xml"
python3 - "$REL/appcast.xml" "$VERSION" "$REPO_RAW" "$ZIP" "$SIG_ATTRS" <<'EOF'
import sys
from email.utils import formatdate
from xml.sax.saxutils import escape, quoteattr

out, version, repo_raw, zip_name, sig_attrs = sys.argv[1:]
url = f"{repo_raw}/releases/{zip_name}"
notes = "https://github.com/yuri-research-ai/ToToDoDo/blob/main/CHANGELOG.md"
xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>ToToDoDo</title>
    <item>
      <title>{escape(version)}</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{escape(version)}</sparkle:version>
      <sparkle:shortVersionString>{escape(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>{escape(notes)}</sparkle:fullReleaseNotesLink>
      <enclosure url={quoteattr(url)} type="application/octet-stream" {sig_attrs} />
    </item>
  </channel>
</rss>
"""
with open(out, "w") as f:
    f.write(xml)
EOF

if [ "${TOTODODO_SKIP_INSTALL_SH:-}" != 1 ]; then
  say "Pointing install.sh at $VERSION"
  SHA="$(shasum -a 256 "$REL/$DMG" | cut -d' ' -f1)"
  sed -i '' \
    -e "s/^VERSION=\".*\"$/VERSION=\"$VERSION\"/" \
    -e "s/^SHA256=\".*\"$/SHA256=\"$SHA\"/" \
    install.sh
fi

if [ "$REL" = "$ROOT/releases" ]; then
  git add releases/ install.sh
  say "Staged ToToDoDo $VERSION. Review 'git status' and commit together with the code."
else
  say "Release written to $REL"
fi

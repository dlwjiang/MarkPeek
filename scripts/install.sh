#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_APP="$ROOT_DIR/build/MarkPeek.app"
DST_APP="/Applications/MarkPeek.app"
EXT_ID="com.markpeek.app.preview"

if [ ! -d "$SRC_APP" ]; then
  "$ROOT_DIR/scripts/build.sh"
fi

echo "==> Installing to $DST_APP..."
rm -rf "$DST_APP"
cp -R "$SRC_APP" "$DST_APP"
xattr -cr "$DST_APP" 2>/dev/null || true

echo "==> Registering Quick Look extension..."
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DST_APP"
pluginkit -a "$DST_APP/Contents/PlugIns/MarkPeekPreview.appex" || true
pluginkit -e use -i "$EXT_ID" || true
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true

echo "==> Extension status:"
pluginkit -m -v -i "$EXT_ID" || true
echo ""
echo "Done! Press Spacebar on any .md file in Finder (or run 'open /Applications/MarkPeek.app' once to tweak settings)."

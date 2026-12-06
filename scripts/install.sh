#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_APP="$ROOT_DIR/build/MarkPeek.app"
DST_APP="/Applications/MarkPeek.app"
STAGING_APP="/Applications/.MarkPeek.app.staging"
BACKUP_APP="/Applications/.MarkPeek.app.backup"
EXT_ID="com.markpeek.app.preview"

if [ ! -d "$SRC_APP" ]; then
  bash "$ROOT_DIR/scripts/build.sh"
fi

echo "==> Staging & verifying $SRC_APP..."
rm -rf "$STAGING_APP" "$BACKUP_APP"
cp -R "$SRC_APP" "$STAGING_APP"
xattr -dr com.apple.quarantine "$STAGING_APP" 2>/dev/null || true
codesign --verify --deep --strict "$STAGING_APP"

echo "==> Installing to $DST_APP..."
if [ -d "$DST_APP" ]; then
  mv "$DST_APP" "$BACKUP_APP"
fi

if mv "$STAGING_APP" "$DST_APP"; then
  rm -rf "$BACKUP_APP"
else
  echo "Install swap failed; restoring previous $DST_APP" >&2
  [ -d "$BACKUP_APP" ] && mv "$BACKUP_APP" "$DST_APP"
  rm -rf "$STAGING_APP"
  exit 1
fi

echo "==> Registering Quick Look extension..."
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DST_APP"
pluginkit -a "$DST_APP/Contents/PlugIns/MarkPeekPreview.appex"
pluginkit -e use -i "$EXT_ID"
qlmanage -r >/dev/null 2>&1 || true

echo "==> Extension status:"
pluginkit -m -v -i "$EXT_ID"
echo ""
echo "Done! Press Spacebar on any .md file in Finder (or run 'open /Applications/MarkPeek.app' once to tweak settings)."

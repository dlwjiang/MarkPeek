#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
MODULE_CACHE="$BUILD_DIR/ModuleCache"
APP_BUNDLE="$BUILD_DIR/MarkPeek.app"
APPEX_BUNDLE="$APP_BUNDLE/Contents/PlugIns/MarkPeekPreview.appex"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE"

ARCH="$(uname -m)"
SDK_PATH="$(xcrun --show-sdk-path --sdk macosx)"
TARGET="${ARCH}-apple-macosx14.0"

CORE_SOURCES=(
  "$ROOT_DIR/Sources/MarkPeekCore/Config.swift"
  "$ROOT_DIR/Sources/MarkPeekCore/DocumentLoader.swift"
  "$ROOT_DIR/Sources/MarkPeekCore/PluginStatus.swift"
  "$ROOT_DIR/Sources/MarkPeekCore/ImageResolver.swift"
  "$ROOT_DIR/Sources/MarkPeekCore/SyntaxHighlighter.swift"
  "$ROOT_DIR/Sources/MarkPeekCore/MarkdownParser.swift"
  "$ROOT_DIR/Sources/MarkPeekCore/HTMLTheme.swift"
)

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APPEX_BUNDLE/Contents/MacOS"
mkdir -p "$MODULE_CACHE"

echo "==> Building MarkPeekPreview.appex ($TARGET)..."
swiftc \
  -O \
  -module-cache-path "$MODULE_CACHE" \
  -parse-as-library \
  -application-extension \
  -sdk "$SDK_PATH" \
  -target "$TARGET" \
  -module-name MarkPeekPreview \
  -framework Foundation \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework QuickLook \
  -framework QuickLookUI \
  -framework UniformTypeIdentifiers \
  -Xlinker -e -Xlinker _NSExtensionMain \
  "${CORE_SOURCES[@]}" \
  "$ROOT_DIR/Sources/MarkPeekPreview/PreviewProvider.swift" \
  -o "$APPEX_BUNDLE/Contents/MacOS/MarkPeekPreview"

cp "$ROOT_DIR/Resources/Preview-Info.plist" "$APPEX_BUNDLE/Contents/Info.plist"

echo "==> Building MarkPeek.app ($TARGET)..."
swiftc \
  -O \
  -module-cache-path "$MODULE_CACHE" \
  -parse-as-library \
  -sdk "$SDK_PATH" \
  -target "$TARGET" \
  -module-name MarkPeek \
  -framework AppKit \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework WebKit \
  -framework UniformTypeIdentifiers \
  "${CORE_SOURCES[@]}" \
  "$ROOT_DIR/Sources/MarkPeekApp/MarkPeekApp.swift" \
  -o "$APP_BUNDLE/Contents/MacOS/MarkPeek"

cp "$ROOT_DIR/Resources/App-Info.plist" "$APP_BUNDLE/Contents/Info.plist"

echo "==> Signing inside-out (ad-hoc local signature)..."
codesign --force --sign - --timestamp=none \
  --entitlements "$ROOT_DIR/Resources/Preview.entitlements" \
  "$APPEX_BUNDLE"

codesign --force --sign - --timestamp=none \
  --entitlements "$ROOT_DIR/Resources/App.entitlements" \
  "$APP_BUNDLE"

codesign --verify --deep --strict "$APP_BUNDLE"
echo "==> Built: $APP_BUNDLE ($(du -sh "$APP_BUNDLE" | awk '{print $1}'))"

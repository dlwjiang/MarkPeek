#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
MODULE_CACHE="$BUILD_DIR/ModuleCache"
mkdir -p "$BUILD_DIR" "$MODULE_CACHE"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE"

ARCH="$(uname -m)"
SDK_PATH="$(xcrun --show-sdk-path --sdk macosx)"
TARGET="${ARCH}-apple-macosx14.0"

echo "==> Compiling & running MarkPeekCoreTests..."
swiftc \
  -O \
  -module-cache-path "$MODULE_CACHE" \
  -parse-as-library \
  -sdk "$SDK_PATH" \
  -target "$TARGET" \
  -framework Foundation \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  "$ROOT_DIR/Sources/MarkPeekCore/Config.swift" \
  "$ROOT_DIR/Sources/MarkPeekCore/DocumentLoader.swift" \
  "$ROOT_DIR/Sources/MarkPeekCore/PluginStatus.swift" \
  "$ROOT_DIR/Sources/MarkPeekCore/ImageResolver.swift" \
  "$ROOT_DIR/Sources/MarkPeekCore/SyntaxHighlighter.swift" \
  "$ROOT_DIR/Sources/MarkPeekCore/MarkdownParser.swift" \
  "$ROOT_DIR/Sources/MarkPeekCore/HTMLTheme.swift" \
  "$ROOT_DIR/Tests/MarkPeekCoreTests.swift" \
  -o "$BUILD_DIR/MarkPeekCoreTests"

"$BUILD_DIR/MarkPeekCoreTests"

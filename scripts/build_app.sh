#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$ROOT_DIR/build/BarDeck.app"
ICON_FILE="$ROOT_DIR/Resources/AppIcon.icns"
# 使用环境变量 BARDECK_CODESIGN_IDENTITY 指定本地证书；未设置时默认采用 ad-hoc (-) 签名
SIGN_IDENTITY="${BARDECK_CODESIGN_IDENTITY:--}"
BUNDLE_ID="com.bardeck.app"

cd "$ROOT_DIR"

if [[ ! -f "$ICON_FILE" ]]; then
  echo "==> [0/4] Generating AppIcon.icns..."
  swift "$SCRIPT_DIR/generate_icon.swift" "$ICON_FILE"
fi

echo "==> [1/4] Building Release arm64 binary..."
swift build -c release --arch arm64

BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
MAIN_BIN="$BIN_DIR/BarDeck"

if [[ ! -x "$MAIN_BIN" ]]; then
  echo "Error: BarDeck binary not found at $MAIN_BIN" >&2
  exit 1
fi

echo "==> [2/4] Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$MAIN_BIN" "$APP_DIR/Contents/MacOS/BarDeck"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ICON_FILE" "$APP_DIR/Contents/Resources/AppIcon.icns"
chmod +x "$APP_DIR/Contents/MacOS/BarDeck"

# 清理扩展属性，避免资源派生文件破坏签名密封校验
xattr -cr "$APP_DIR" 2>/dev/null || true

echo "==> [3/4] Signing BarDeck.app ($SIGN_IDENTITY)..."
codesign --force \
  --sign "$SIGN_IDENTITY" \
  --identifier "$BUNDLE_ID" \
  --timestamp=none \
  "$APP_DIR"

echo "==> [4/4] Verifying code signature..."
codesign --verify --deep --strict "$APP_DIR"
codesign -dvv "$APP_DIR"

echo "Build & sign succeeded: $APP_DIR"

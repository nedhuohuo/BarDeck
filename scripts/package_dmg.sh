#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$ROOT_DIR/build/BarDeck.app"
DMG_PATH="$ROOT_DIR/build/BarDeck-1.0.0-arm64.dmg"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bardeck-dmg-stage.XXXXXX")"

cleanup() {
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

if [[ ! -d "$APP_DIR" ]]; then
  echo "Error: $APP_DIR not found. Run ./scripts/build_app.sh first." >&2
  exit 1
fi

echo "==> [1/3] Staging DMG payload..."
cp -R "$APP_DIR" "$STAGE_DIR/BarDeck.app"
ln -s /Applications "$STAGE_DIR/Applications"

echo "==> [2/3] Creating compressed DMG at $DMG_PATH..."
rm -f "$DMG_PATH"
hdiutil create \
  -volname "BarDeck" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

echo "==> [3/3] Verifying DMG integrity..."
hdiutil verify "$DMG_PATH"

echo "DMG packaging succeeded: $DMG_PATH"

#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Rekord.app"
DMG_OUT="$DIST_DIR/Rekord.dmg"
STAGE_DIR="$DIST_DIR/.dmg-stage"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "==> Rekord.app not found, building app first..."
  "$ROOT_DIR/scripts/build-app.sh"
fi

echo "==> Staging DMG contents..."
rm -rf "$STAGE_DIR" "$DMG_OUT"
mkdir -p "$STAGE_DIR"
cp -a "$APP_BUNDLE" "$STAGE_DIR/Rekord.app"
ln -s /Applications "$STAGE_DIR/Applications"

echo "==> Creating compressed DMG installer at $DMG_OUT..."
hdiutil create \
  -volname "Rekord" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_OUT"

rm -rf "$STAGE_DIR"

echo "==> Verifying DMG integrity..."
hdiutil verify "$DMG_OUT"

echo "==> DMG ready:"
ls -lh "$DMG_OUT"

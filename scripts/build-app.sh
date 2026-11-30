#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/app"
FFMPEG_DIR="$ROOT_DIR/vendor/ffmpeg"
FFMPEG_BIN="$FFMPEG_DIR/ffmpeg"
FFMPEG_COPYING="$FFMPEG_DIR/COPYING.LGPLv2.1"
FFMPEG_LICENSE="$FFMPEG_DIR/LICENSE.md"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="Rekord"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

if [[ ! -x "$FFMPEG_BIN" ]]; then
  echo "ERROR: Vendored ffmpeg binary not found at $FFMPEG_BIN" >&2
  exit 1
fi

for license_file in "$FFMPEG_COPYING" "$FFMPEG_LICENSE"; do
  if [[ ! -f "$license_file" ]]; then
    echo "ERROR: Required FFmpeg license file not found at $license_file" >&2
    exit 1
  fi
done

FFMPEG_ARCHS="$(lipo -archs "$FFMPEG_BIN")"
echo "==> Vendored ffmpeg architectures: $FFMPEG_ARCHS"

echo "==> Running RekordCore verification tests (WebP + GIF)..."
(cd "$APP_DIR" && swift run RekordTests)

echo "==> Building Rekord (release)..."
(cd "$APP_DIR" && swift build -c release --product Rekord)

BUILT_BIN="$(cd "$APP_DIR" && swift build -c release --show-bin-path)/Rekord"
if [[ ! -x "$BUILT_BIN" ]]; then
  echo "ERROR: Built executable not found at $BUILT_BIN" >&2
  exit 1
fi

BUILT_ARCHS="$(lipo -archs "$BUILT_BIN")"
for arch in $BUILT_ARCHS; do
  if [[ " $FFMPEG_ARCHS " != *" $arch "* ]]; then
    echo "ERROR: Architecture mismatch — Rekord built for [$BUILT_ARCHS], but vendor/ffmpeg/ffmpeg only supports [$FFMPEG_ARCHS]." >&2
    exit 1
  fi
done

ARCH_PRIORITY_XML=""
for arch in $FFMPEG_ARCHS; do
  ARCH_PRIORITY_XML+="        <string>${arch}</string>"$'\n'
done

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR/ffmpeg-licenses"

cp "$BUILT_BIN" "$MACOS_DIR/Rekord"
chmod +x "$MACOS_DIR/Rekord"

cp "$FFMPEG_BIN" "$RESOURCES_DIR/ffmpeg"
chmod +x "$RESOURCES_DIR/ffmpeg"

cp "$FFMPEG_COPYING" "$RESOURCES_DIR/ffmpeg-licenses/COPYING.LGPLv2.1"
cp "$FFMPEG_LICENSE" "$RESOURCES_DIR/ffmpeg-licenses/LICENSE.md"

# Generate macOS AppIcon.icns
ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
swift "$ROOT_DIR/scripts/generate-icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Rekord</string>
    <key>CFBundleExecutable</key>
    <string>Rekord</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.nizaraf.rekord</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Rekord</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSArchitecturePriority</key>
    <array>
${ARCH_PRIORITY_XML}    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Rekord membutuhkan izin Screen Recording untuk menangkap screenshot (PNG, JPG, WebP, AVIF, PDF) dan merekam area layar ke WebP, GIF, atau MP4.</string>
</dict>
</plist>
PLIST

SIGN_IDENTITY="${REKORD_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  for candidate in "Developer ID Application" "Rekord Local" "Apple Development"; do
    MATCH="$(printf '%s\n' "$IDENTITIES" | grep -m1 "$candidate" | sed -E 's/.*"([^"]+)".*/\1/' || true)"
    if [[ -n "$MATCH" ]]; then
      SIGN_IDENTITY="$MATCH"
      break
    fi
  done
fi

if [[ -n "$SIGN_IDENTITY" ]]; then
  echo "==> Signing with Keychain certificate: $SIGN_IDENTITY"
  codesign --force --deep --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE" 2>/dev/null \
    || codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "==> Applying ad-hoc codesign (tip: create a 'Rekord Local' Code Signing cert in Keychain Access to preserve permissions across rebuilds)..."
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "==> Done! App bundle ready at:"
ls -lh "$APP_BUNDLE"
du -sh "$APP_BUNDLE"

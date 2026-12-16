#!/bin/bash
# Builds Spacey.app into ./build and (optionally) installs it to /Applications.
#   scripts/build-app.sh            # build only
#   scripts/build-app.sh --install  # build + copy to /Applications + relaunch
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/Spacey.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Spacey "$APP/Contents/MacOS/Spacey"

# App icon, drawn by the app itself from the same vector mark as the menu bar icon.
rm -rf build/AppIcon.iconset
.build/release/Spacey render-icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.spacey</string>
  <key>CFBundleName</key><string>Spacey</string>
  <key>CFBundleExecutable</key><string>Spacey</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Sign with a stable identity if one exists (keeps the Accessibility grant across rebuilds),
# otherwise ad-hoc (you must re-grant Accessibility after each rebuild).
IDENTITY="${SPACEY_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]] && security find-identity -v -p codesigning | grep -q "Spacey Local"; then
  IDENTITY="Spacey Local"
fi
codesign --force --deep --sign "${IDENTITY:--}" "$APP"
echo "built $APP (signed: ${IDENTITY:-ad-hoc})"

if [[ "${1:-}" == "--install" ]]; then
  DEST=/Applications
  [[ -w "$DEST" ]] || DEST="$HOME/Applications"   # managed Macs: no write access to /Applications
  mkdir -p "$DEST"
  pkill -x Spacey || true
  rm -rf "$DEST/Spacey.app"
  cp -R "$APP" "$DEST/"
  open "$DEST/Spacey.app"
  echo "installed to $DEST and launched"
fi

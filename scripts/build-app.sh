#!/bin/bash
# Builds SpaceKeeper.app into ./build and (optionally) installs it to /Applications.
#   scripts/build-app.sh            # build only
#   scripts/build-app.sh --install  # build + copy to /Applications + relaunch
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/SpaceKeeper.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SpaceKeeper "$APP/Contents/MacOS/SpaceKeeper"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.spacekeeper</string>
  <key>CFBundleName</key><string>SpaceKeeper</string>
  <key>CFBundleExecutable</key><string>SpaceKeeper</string>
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
IDENTITY="${SPACEKEEPER_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]] && security find-identity -v -p codesigning | grep -q "SpaceKeeper Local"; then
  IDENTITY="SpaceKeeper Local"
fi
codesign --force --deep --sign "${IDENTITY:--}" "$APP"
echo "built $APP (signed: ${IDENTITY:-ad-hoc})"

if [[ "${1:-}" == "--install" ]]; then
  DEST=/Applications
  [[ -w "$DEST" ]] || DEST="$HOME/Applications"   # managed Macs: no write access to /Applications
  mkdir -p "$DEST"
  pkill -x SpaceKeeper || true
  rm -rf "$DEST/SpaceKeeper.app"
  cp -R "$APP" "$DEST/"
  open "$DEST/SpaceKeeper.app"
  echo "installed to $DEST and launched"
fi

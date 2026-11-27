#!/bin/zsh
# Build FeederBar.app (menu bar app) next to this script.
set -euo pipefail
cd "$(dirname "$0")"
APP=FeederBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15.0 \
  FeederBar.swift Panel.swift Theme.swift History.swift -o "$APP/Contents/MacOS/FeederBar"
cp ../feeder.py "$APP/Contents/Resources/feeder.py"
# App icon: same artwork as the Android launcher icon.
rm -rf build/AppIcon.iconset && mkdir -p build
swift make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>FeederBar</string>
  <key>CFBundleDisplayName</key><string>喂食器</string>
  <key>CFBundleIdentifier</key><string>local.feederbar</string>
  <key>CFBundleExecutable</key><string>FeederBar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null
echo "built $(pwd)/$APP"

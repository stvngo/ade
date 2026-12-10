#!/bin/bash
# Builds ADE and wraps it in a proper macOS app bundle (needed for Calendar access).
#   ./scripts/bundle.sh            -> build/ADE.app (release)
#   ./scripts/bundle.sh --install  -> also copies to /Applications
#   ./scripts/bundle.sh --run      -> build and launch
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=release
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/ADE"

APP=build/ADE.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ADE"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

VERSION="$(git describe --tags --always 2>/dev/null || echo 0.1)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ADE</string>
  <key>CFBundleDisplayName</key><string>ADE</string>
  <key>CFBundleIdentifier</key><string>dev.ade.app</string>
  <key>CFBundleExecutable</key><string>ADE</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>dev.ade.app</string>
    <key>CFBundleURLSchemes</key><array><string>ade</string></array>
  </dict></array>
  <key>NSCalendarsFullAccessUsageDescription</key>
  <string>ADE shows today's events and lets your agents read your calendar with the ade CLI.</string>
  <key>NSRemindersFullAccessUsageDescription</key>
  <string>ADE syncs your to-do list with a Reminders list so it's on your phone too.</string>
  <key>NSRemindersUsageDescription</key>
  <string>ADE syncs your to-do list with a Reminders list so it's on your phone too.</string>
  <key>NSCalendarsUsageDescription</key>
  <string>ADE shows today's events and lets your agents read your calendar with the ade CLI.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"

for arg in "$@"; do
  case "$arg" in
    --install) rm -rf /Applications/ADE.app && cp -R "$APP" /Applications/ && echo "Installed to /Applications/ADE.app" ;;
    --run) open "$APP" ;;
  esac
done

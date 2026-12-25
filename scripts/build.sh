#!/bin/bash
# Builds build/Marka.app. Add --install to copy it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f Resources/web/vendor/mermaid.min.js ] || scripts/vendor.sh
[ -f Resources/AppIcon.icns ] || swift scripts/icon.swift Resources/AppIcon.icns
swift build -c release --product Marka
APP=build/Marka.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Marka" "$APP/Contents/MacOS/"
strip -x "$APP/Contents/MacOS/Marka"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/web "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
if [ "${1:-}" = "--install" ]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Marka.app
  cp -R "$APP" ~/Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Marka.app
  echo "Installed ~/Applications/Marka.app"
fi
du -sh "$APP"

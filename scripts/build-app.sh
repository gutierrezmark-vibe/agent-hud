#!/bin/bash
# Builds dist/AgentHUD.app (release, ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=dist/AgentHUD.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/AgentHUD "$APP/Contents/MacOS/"
cp resources/Info.plist "$APP/Contents/"
cp -R web "$APP/Contents/Resources/web"
if [ ! -f dist/AppIcon.icns ]; then
  T=$(mktemp -d); swift scripts/make-icon.swift "$T/icon.png"
  mkdir "$T/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$T/icon.png" --out "$T/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$T/icon.png" --out "$T/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$T/AppIcon.iconset" -o dist/AppIcon.icns; rm -rf "$T"
fi
cp dist/AppIcon.icns "$APP/Contents/Resources/"
codesign -s - --force --deep "$APP" 2>/dev/null
echo "Built $APP"

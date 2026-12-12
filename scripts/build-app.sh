#!/bin/bash
# Builds dist/AgentHUD.app (release; signed with the local AgentHUD certificate if set up, else ad-hoc).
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
# Sign with the local certificate when there is one (scripts/make-signing-cert.sh): macOS then keeps AgentHUD's
# Accessibility permission across rebuilds. Otherwise ad-hoc, and the permission has to be granted again after each build.
KC=~/Library/Keychains/agenthud-signing.keychain-db
PWF=~/.claude/agent-hud/signing-keychain.pass
ID=""
if [ -f "$KC" ] && [ -f "$PWF" ]; then
  security unlock-keychain -p "$(cat "$PWF")" "$KC" 2>/dev/null || true
  ID=$(security find-identity -p codesigning "$KC" 2>/dev/null | awk '/AgentHUD Local Signing/{print $2; exit}')
fi
if [ -n "$ID" ]; then
  codesign -s "$ID" --keychain "$KC" --force --deep "$APP"
  echo "Signed with AgentHUD Local Signing"
else
  codesign -s - --force --deep "$APP" 2>/dev/null
  echo "Signed ad-hoc (run scripts/make-signing-cert.sh to keep Accessibility across rebuilds)"
fi
echo "Built $APP"

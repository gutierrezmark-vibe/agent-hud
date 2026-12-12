#!/bin/bash
# Build AgentHUD, copy it to ~/Applications, install the hook relay, the usage mod and the Kokoro voice.
#   scripts/install.sh              install everything
#   scripts/install.sh --login      also start AgentHUD (in the background) at login
#   scripts/install.sh --no-voice   skip the ~336 MB Kokoro voice download (macOS voice is used instead)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
LOGIN=0; VOICE=1
for a in "$@"; do case "$a" in --login) LOGIN=1;; --no-voice) VOICE=0;; esac; done
command -v swift >/dev/null || { echo "Needs the Swift toolchain: run  xcode-select --install  then try again."; exit 1; }
scripts/make-signing-cert.sh || echo "No signing certificate: Accessibility will need granting again after each update."
scripts/build-app.sh
mkdir -p ~/Applications ~/.claude/agent-hud
pkill -x AgentHUD 2>/dev/null || true
rm -rf ~/Applications/AgentHUD.app && cp -R dist/AgentHUD.app ~/Applications/
install -m 755 hooks/hook.sh ~/.claude/agent-hud/hook.sh
python3 scripts/hooks.py install "$ROOT"
[ "$VOICE" = 1 ] && scripts/install-voice.sh
if [ "$LOGIN" = 1 ]; then
  PL=~/Library/LaunchAgents/local.agenthud.plist
  mkdir -p ~/Library/LaunchAgents
  cat > "$PL" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.agenthud</string>
  <key>ProgramArguments</key><array><string>$HOME/Applications/AgentHUD.app/Contents/MacOS/AgentHUD</string><string>--background</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLIST
  echo "Login item: $PL"
fi
open -g ~/Applications/AgentHUD.app --args --background
echo "AgentHUD is running in the menu bar. Open the HUD from its menu, or http://127.0.0.1:47823"
echo "Restart any open Claude Code sessions so they pick up the hooks and the usage mod."

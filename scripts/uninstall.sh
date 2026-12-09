#!/bin/bash
# Remove the AgentHUD hooks, usage mod registration, relay, voice, login item and app.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/hooks.py remove
pkill -x AgentHUD 2>/dev/null || true
pkill -f "agent-hud/tts/kokoro_server.py" 2>/dev/null || true
rm -rf ~/.claude/agent-hud ~/Library/LaunchAgents/local.agenthud.plist ~/Applications/AgentHUD.app
echo "AgentHUD removed."

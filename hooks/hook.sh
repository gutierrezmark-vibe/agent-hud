#!/bin/sh
# AgentHUD relay: forwards a Claude Code hook event (JSON on stdin) to the AgentHUD app.
# Costs no tokens. If the app is not running, curl fails in <0.3s and Claude carries on.
# The app only ever answers with text for PreToolUse on screen-control tools (to hold or
# block them); every other event gets an empty reply, so nothing is added to Claude's context.
out=$(curl -s --connect-timeout 0.3 -m 45 -H 'X-AgentHUD: 1' -H 'Content-Type: application/json' \
  --data-binary @- http://127.0.0.1:47823/hook 2>/dev/null)
[ -n "$out" ] && printf '%s\n' "$out"
exit 0

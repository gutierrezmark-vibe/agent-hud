#!/bin/bash
# Plays a fake Claude session into a running AgentHUD so you can see every state,
# including the screen-takeover countdown. Touches nothing but the HUD.
U=http://127.0.0.1:47823/hook
SID=${SID:-demo-$(date +%s)}
CWD=${CWD:-/Users/demo/projects/stepboard}
send() { curl -s -m 45 -H 'X-AgentHUD: 1' --data-binary "$1" $U; echo; }
ev() { send "{\"hook_event_name\":\"$1\",\"session_id\":\"$SID\",\"cwd\":\"$CWD\",\"permission_mode\":\"default\"$2}"; }
tool() { ev "$1" ",\"tool_name\":\"$2\",\"tool_use_id\":\"$3\",\"tool_input\":$4${5:-}"; }
P=${PACE:-1}
trap 'ev SessionEnd ",\"reason\":\"demo exit\"" >/dev/null 2>&1' EXIT
trap 'exit 0' INT TERM
w() { sleep "$(echo "$1 * $P" | bc)"; }

ev SessionStart ',"source":"startup"'; w 1
ev UserPromptSubmit ',"prompt":"Export the board as SVG, check it in Fusion, then click through the Fusion import dialog for me"'; w 2.5
tool PreToolUse Read t1 '{"file_path":"/x/src/export.ts"}'; w 0.8
tool PostToolUse Read t1 '{"file_path":"/x/src/export.ts"}'; w 1.5
tool PreToolUse Grep t2 '{"pattern":"px@96"}'; w 0.6
tool PostToolUse Grep t2 '{"pattern":"px@96"}'; w 1
tool PreToolUse Agent t3 '{"description":"Audit SVG unit scaling","subagent_type":"Explore"}'; w 0.3
ev SubagentStart ',"agent_id":"ag1","agent_type":"Explore"'; w 0.8
for i in 1 2 3 4; do
  send "{\"hook_event_name\":\"PreToolUse\",\"session_id\":\"$SID\",\"cwd\":\"$CWD\",\"agent_id\":\"ag1\",\"tool_name\":\"Read\",\"tool_use_id\":\"s$i\",\"tool_input\":{\"file_path\":\"/x/f$i.ts\"}}"; w 0.5
  send "{\"hook_event_name\":\"PostToolUse\",\"session_id\":\"$SID\",\"cwd\":\"$CWD\",\"agent_id\":\"ag1\",\"tool_name\":\"Read\",\"tool_use_id\":\"s$i\",\"tool_input\":{}}"; w 0.4
done
ev SubagentStop ',"agent_id":"ag1","agent_type":"Explore"'
tool PostToolUse Agent t3 '{"description":"Audit SVG unit scaling"}'; w 2
tool PreToolUse Edit t4 '{"file_path":"/x/src/export.ts"}'; w 0.5
tool PostToolUse Edit t4 '{}'; w 0.8
tool PreToolUse Bash t5 '{"command":"npm test","description":"Run the export test suite"}'; w 3
tool PostToolUse Bash t5 '{}'; w 1.5
tool PreToolUse mcp__computer-use__screenshot t6 '{}'; w 1
tool PostToolUse mcp__computer-use__screenshot t6 '{}'; w 2
echo ">> screen takeover: countdown starts now (hold the mouse still, or click GO / BLOCK)"
tool PreToolUse mcp__computer-use__computer_batch t7 '{"actions":[{"action":"left_click","coordinate":[640,420]},{"action":"type","text":"board.svg"},{"action":"key","text":"Return"}]}'
w 2.5
tool PostToolUse mcp__computer-use__computer_batch t7 '{}'; w 3
tool PreToolUse mcp__computer-use__screenshot t8 '{}'; w 1
tool PostToolUse mcp__computer-use__screenshot t8 '{}'; w 2
tool PreToolUse mcp__computer-use__left_click t9 '{"coordinate":[900,610]}'; w 1.5
tool PostToolUse mcp__computer-use__left_click t9 '{}'; w 1.5
tool PreToolUse mcp__computer-use__release_full_control t10 '{}'
tool PostToolUse mcp__computer-use__release_full_control t10 '{}'; w 2.5
ev PermissionRequest ',"tool_name":"Bash","tool_input":{"command":"git push","description":"Push the export fix"}'; w 4
tool PreToolUse Bash t11 '{"command":"git push","description":"Push the export fix"}'; w 1.5
tool PostToolUse Bash t11 '{}'; w 1.5
ev Stop ',"last_assistant_message":"Exported board.svg at 96 px/in, imported it into Fusion and confirmed the outline is 412.3 mm wide. Pushed the fix."'

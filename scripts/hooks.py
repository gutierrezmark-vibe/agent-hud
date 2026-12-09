#!/usr/bin/env python3
"""Add or remove the AgentHUD hooks in ~/.claude/settings.json (backs the file up first)."""
import json, os, shutil, sys, time

SETTINGS = os.path.expanduser("~/.claude/settings.json")
HOOK = os.path.expanduser("~/.claude/agent-hud/hook.sh")
# PreToolUse is synchronous so the app can hold a screen-control action for its countdown.
# Everything else runs async: Claude never waits on it.
SYNC = ["PreToolUse"]
ASYNC = ["PostToolUse", "PostToolUseFailure", "PermissionRequest", "PermissionDenied", "Notification",
         "UserPromptSubmit", "Stop", "StopFailure", "SubagentStart", "SubagentStop", "SessionStart",
         "SessionEnd", "PreCompact", "PostCompact"]

def ours(entry):
    return any("agent-hud/hook.sh" in h.get("command", "") for h in entry.get("hooks", []))

MARKET = "agent-hud"
PLUGIN = "agent-hud-usage@agent-hud"

def main(mode, root=None):
    data = {}
    if os.path.exists(SETTINGS):
        with open(SETTINGS) as f:
            data = json.load(f)
        bdir = os.path.expanduser("~/.claude/backups")
        os.makedirs(bdir, exist_ok=True)
        shutil.copy2(SETTINGS, os.path.join(bdir, f"settings.json.agenthud-{int(time.time())}"))
    hooks = data.setdefault("hooks", {})
    for ev in list(hooks):
        hooks[ev] = [e for e in hooks[ev] if not ours(e)]
        if not hooks[ev]:
            del hooks[ev]
    if mode == "install":
        for ev in SYNC + ASYNC:
            h = {"type": "command", "command": HOOK, "timeout": 60 if ev in SYNC else 10}
            if ev in ASYNC:
                h["async"] = True
            hooks.setdefault(ev, []).append({"hooks": [h]})
    if not hooks:
        del data["hooks"]
    # The usage mod ships in this repo; register the repo as a local marketplace and enable it.
    markets = data.setdefault("extraKnownMarketplaces", {})
    enabled = data.setdefault("enabledPlugins", {})
    markets.pop(MARKET, None); enabled.pop(PLUGIN, None)
    if mode == "install" and root:
        markets[MARKET] = {"source": {"source": "directory", "path": root}}
        enabled[PLUGIN] = True
    if not markets: del data["extraKnownMarketplaces"]
    if not enabled: del data["enabledPlugins"]
    tmp = SETTINGS + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, SETTINGS)
    print(f"{'Installed' if mode == 'install' else 'Removed'} AgentHUD hooks in {SETTINGS}")

if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "install", sys.argv[2] if len(sys.argv) > 2 else None)

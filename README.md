# AgentHUD

A native macOS HUD that shows what every Claude Code session on your Mac is doing, live. It warns you
(on screen and out loud) before Claude takes your mouse and keyboard, and shows your context window,
plan limits, cost and cache state.

Everything is local and **costs no tokens**. Activity comes from Claude Code **hooks**. Usage numbers
come from a small Claude Code mod (`agent-hud-usage`) that forwards the reading Claude Code already has.
Speech comes from **Kokoro**, an open-source voice model that runs on your Mac.

## Install

The only requirement is the Swift toolchain (`xcode-select --install`). The voice also needs
[uv](https://docs.astral.sh/uv/) or Python 3.10+; without them it falls back to the macOS voice.

```bash
git clone https://github.com/gutierrezmark-vibe/agent-hud.git ~/agent-hud
cd ~/agent-hud
scripts/install.sh --login
```

This builds the app into `~/Applications`, installs the hooks and the usage mod into
`~/.claude/settings.json` (backed up to `~/.claude/backups/` first), downloads the Kokoro voice (~336 MB),
and starts AgentHUD at login. Restart any open Claude Code sessions afterwards.

Options: `--no-voice` skips the voice download. Remove everything with `scripts/uninstall.sh`.
Keep the clone where it is: the usage mod loads from it.

## What it shows
| State | Meaning |
|---|---|
| THINKING | Claude is generating (no tool running) |
| WORKING | A tool is running (Bash, Edit, Agent…) |
| WATCHING SCREEN / BROWSING / OPERATING APP | Screenshots, browser tools, background app control |
| TAKING CONTROL | Claude asked for the screen; countdown running |
| IN CONTROL | Claude is driving the mouse/keyboard (holds 20 s after its last action) |
| NEEDS YOU | Permission prompt, question, approval dialog |
| RUNNING · 2 AGENTS | The chat's own reply is finished, but subagents or background commands it started are still running |
| DONE / ERROR | Turn finished (and nothing it started is still running) / failed |

- **Sessions:** current tool, your last prompt, Claude's last reply, subagents, context in use on each chat ("128K / 400K · 32%" with a bar, like the Claude app's Context panel; tokens come from the chat's transcript, the window from the usage mod), a token total in the top bar, model and effort, cost, and prompt-cache warm/cold.
- **Live telemetry:** one panel per session and per running subagent. Close one with its **×**; it comes back when that chat or agent does something new, or with **N closed · show** in the feed header. Chat lanes hide by themselves after 30 min without activity, finished subagent lanes 2 min after they finish.
- **Apps:** Claude Code and Brio report through the hooks (Brio runs Claude Code underneath). Enchanté has no hooks; AgentHUD reads its chat logs in `~/Library/Application Support/Enchanté/transcripts/` instead.
- **Subagents that never report back** (chat closed or restarted) stop counting as running after 10 min without any sign of life (20 min while one of their tools runs); background commands after their own time limit.
- **Top bar:** the status, session/subagent/event counts, and 5-hour and weekly limit gauges.
- **Reactor:** size, glow and motion sliders, plus an off switch.
- **Voice:** choice of voice, speed, and which events are spoken (screen, needs you, done, summaries, errors, subagents).

## Screen guard
Before Claude's first mouse/keyboard action, or after you touch the mouse between its actions, the app
holds that action. You get an amber screen-edge glow, a countdown panel, a sound and a spoken warning.
While you're using the mouse or keyboard, the countdown resets. **GO NOW** lets the action through.
**BLOCK**, or 30 s of you still working, denies it with a message telling Claude to ask first.
Brio drives the screen with scripts rather than Claude Code's computer-use tools; the guard also catches those: `safari-control` steps that click, drag, scroll, type, press keys or bring Safari forward, `osascript` System Events keystrokes/clicks and `cliclick`. Screenshots, `read` steps and Safari JavaScript only show as watching / operating. Enchanté can't be held back (no hooks): the glow and panel show while its log says it is using the mouse or keyboard.
If an action never reports back (you pressed Esc, say), the screen is released after 60 s.

## Claude using an app (Safari, OmniGraffle…)
Work in an app that doesn't move your mouse gets its own heads-up: a cyan screen edge, a **CLAUDE IS USING SAFARI**
pill ("hands off"), a spoken warning, and **SAFARI IS YOURS** when it lets go. The first action of a stint waits 1.5 s
(amber, **ABOUT TO USE SAFARI**) so a window that pops up doesn't catch you mid-typing. It covers `safari-control` `js` /
`press` steps, AppleScript (`osascript -e 'tell application "…"'` or an `.applescript` file), Claude Code's own `app_*`
tools, and **scripts that do those things from inside**: for a `python3`/`bash`/`node`… script about to run, the HUD
reads the script (and the `.applescript` files it names) for `safari-control`, `osascript` and `cliclick`. Camden's Web
Modeler push (`push_wm.py`) is caught this way and stays on for as long as the push runs. Scripts that press keys or
click (System Events, `cliclick`) get the full countdown instead. Commands that only read, search or write those
scripts, and text inside here-documents, don't count. The stint ends when the reply finishes or after 30 s with no app
action. Menu: *Warn When Claude Uses an App*, *Pause Before Claude Starts Using an App*, *Mark Safari as Mine Again*.
With several displays, the app (and Chrome) heads-up lights only the display(s) showing that app's windows, and its pill
moves there too; if no window is found (minimised, another Space) every display lights up. `AgentHUD --where Safari`
shows which display that is. The red screen-takeover warning still covers every display.
**Autodesk Fusion** counts too: the Fusion MCP tools (`…__fusion_mcp_execute` / `_read` / `_update`, whatever the
client's prefix) and scripts that call its server on `127.0.0.1:27182` (`fusion_mcp_bridge.py`, pipelines and job
scripts that use it) show **CLAUDE IS USING AUTODESK FUSION**, and a long Fusion script keeps the warning up while it
runs. API-documentation, licensing and project-list lookups don't touch the open design and don't warn.
`AgentHUD --classify "<command>" [folder]` prints what the guard makes of a command, handy when a warning seems missing.
`AgentHUD --render-overlay <folder>` and `AgentHUD --render-hud <file.png>` draw the overlay states and the HUD page to PNGs
(no screen recording needed), for checking a UI change.
The overlay is excluded from screen capture, so Claude's screenshots don't see it.

## Claude in Chrome
Claude acting in your real Chrome gets its own warning: a violet screen edge, a **CLAUDE IS USING CHROME** pill,
a spoken heads-up, and **CHROME IS YOURS** when it lets go. There is no countdown, because Chrome actions go to
the tab through the extension and don't move your mouse.
- **From Claude Code** (the `mcp__claude-in-chrome__*` tools): seen through hooks before each action. The first
  action of a stint waits 1.5 s while the pill says **ABOUT TO USE CHROME**. Screenshots and page reads only show as browsing.
  The stint ends when Claude's reply ends, or 15 s after the last Chrome action.
- **From the extension's side panel**: it sends no hooks, so AgentHUD reads the panel through **Accessibility**
  (System Settings › Privacy & Security › Accessibility; the menu has *Allow Accessibility…*). When you send it a task
  the panel shows "Claude is responding": **CLAUDE IN CHROME IS STARTING** (a second or two before its first action).
  While a tool runs: **CLAUDE IS USING CHROME**. "Claude finished the response": **CHROME IS YOURS** right away.
  It appears as a "Claude in Chrome" lane. If the panel can't be read, Chrome's "“Claude” started debugging this
  browser" bar is used instead (it lingers ~25 s after the last action).
  The install script creates a local signing certificate (`scripts/make-signing-cert.sh`, kept in its own keychain) so
  this permission survives updates; without it, each rebuild needs AgentHUD removed (–) and added (+) again in that list.
Menu: *Watch Claude in Chrome*, *Pause Before Claude Starts Using Chrome*, *Mark Chrome as Mine Again*.

## Controls
- **Menu bar:** the ◆ shows the global state. Its menu opens the HUD (also at http://127.0.0.1:47823) and toggles the guard, countdown, edge glow, pop-ups, sounds, voice and always-on-top.
- **HUD window:** drag it by its top bar. **Window → Always on Top** is ⇧⌘T.
- `scripts/demo.sh` plays a fake session, including a takeover countdown.
- `.build/release/AgentHUD --selftest <folder>` runs the built-in checks (fake events, no network).

If the app isn't running, the hook gives up in about 10 ms and Claude carries on normally.

## Third-party
- three.js (MIT), vendored in `web/vendor`.
- Kokoro-82M (Apache 2.0) via [kokoro-onnx](https://github.com/thewh1teagle/kokoro-onnx) (MIT). The model is downloaded at install, not stored in this repo.

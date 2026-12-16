import Foundation

/// `AgentHUD --selftest <folder>`: feeds made-up hook events and transcript lines (written into <folder>) through the
/// real Monitor and checks the resulting status. No network, no window. Exit code 0 = all passed.
enum SelfTest {
    static var failures = 0
    static var count = 0

    static func check(_ ok: Bool, _ what: String) {
        count += 1
        if !ok { failures += 1 }
        print("\(ok ? "PASS" : "FAIL")  \(what)")
    }

    static func ev(_ m: Monitor, _ name: String, _ sid: String, _ extra: [String: Any] = [:]) {
        var j: [String: Any] = ["hook_event_name": name, "session_id": sid, "cwd": "/Users/test/project"]
        for (k, v) in extra { j[k] = v }
        m.ingest(j) { _ in }
    }

    static func append(_ path: String, _ objs: [[String: Any]]) {
        var d = FileManager.default.contents(atPath: path) ?? Data()
        for o in objs { d.append(try! JSONSerialization.data(withJSONObject: o)); d.append(0x0A) }
        FileManager.default.createFile(atPath: path, contents: d)
    }

    static func notice(_ id: String, _ status: String) -> [String: Any] {
        ["type": "queue-operation", "operation": "enqueue",
         "content": "<task-notification>\n<task-id>\(id)</task-id>\n<status>\(status)</status>\n<summary>Agent finished</summary>\n</task-notification>"]
    }

    static func run(dir: String) -> Int32 {
        let fm = FileManager.default
        let root = (dir as NSString).appendingPathComponent("selftest-\(Int(Date().timeIntervalSince1970))")
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        let m = Monitor()
        m.muted = true
        m.enchanteDir = root + "/enchante"   // never the real one

        // 1. The screenshot case: the chat's reply ends while its background subagent keeps working.
        let sid = "chat-1"
        let tp = root + "/chat-1.jsonl"
        append(tp, [["type": "user", "entrypoint": "sdk-ts", "message": ["role": "user", "content": "see if you can make sense of this email"]]])
        ev(m, "SessionStart", sid, ["source": "startup", "transcript_path": tp])
        check(m.sessions[sid]?.app == "Brio", "app read from transcript entrypoint (sdk-ts = Brio)")
        ev(m, "UserPromptSubmit", sid, ["prompt": "build the kit"])
        ev(m, "PreToolUse", sid, ["tool_name": "Agent", "tool_use_id": "t1", "tool_input": ["description": "Build stencil kit", "subagent_type": "general-purpose", "run_in_background": true]])
        ev(m, "SubagentStart", sid, ["agent_id": "A1", "agent_type": "general-purpose"])
        ev(m, "PostToolUse", sid, ["tool_name": "Agent", "tool_use_id": "t1", "tool_input": ["description": "Build stencil kit"],
                                   "tool_response": ["isAsync": true, "status": "async_launched", "agentId": "A1", "description": "Build stencil kit"]])
        let s = m.sessions[sid]!
        check(s.agents["A1"]?.ended == nil, "background agent is still running after its launch returns")
        check(s.agents["A1"]?.desc == "Build stencil kit", "background agent keeps its description")
        ev(m, "Stop", sid, ["last_assistant_message": "I've started a helper."])
        check(s.phase == .done, "chat's own reply is done")
        check(s.effectivePhase == .agents, "chat shows RUNNING (waiting on agents), not DONE")
        check(m.globalPhase == .agents, "menu bar / top status follows the running agent")
        check(m.globalTitle == "RUNNING · 1 AGENT", "status text: \(m.globalTitle)")
        ev(m, "PreToolUse", sid, ["agent_id": "A1", "agent_type": "general-purpose", "tool_name": "Read", "tool_use_id": "a1", "tool_input": ["file_path": "/x/map.md"]])
        ev(m, "PostToolUse", sid, ["agent_id": "A1", "tool_name": "Read", "tool_use_id": "a1", "tool_input": ["file_path": "/x/map.md"]])
        check(s.agents["A1"]?.toolCount == 1, "subagent's own tools are counted on its lane")
        check(s.phase == .done && s.effectivePhase == .agents, "subagent tools don't change the finished main reply")
        ev(m, "SubagentStop", sid, ["agent_id": "A1", "agent_type": "general-purpose"])
        check(s.effectivePhase == .done, "DONE once the last subagent finishes")
        check(m.globalTitle == "DONE", "status text back to DONE")

        // 2. Resumed with SendMessage: same lane, no duplicate.
        ev(m, "PreToolUse", sid, ["tool_name": "SendMessage", "tool_use_id": "t2", "tool_input": ["to": "A1", "message": "more"]])
        check(s.agents["A1"]?.ended == nil, "SendMessage brings the finished agent back to running")
        ev(m, "SubagentStart", sid, ["agent_id": "A1", "agent_type": "general-purpose"])
        check(s.agentOrder.filter { $0 == "A1" }.count == 1, "agent resumed twice still has one lane (was the '6 panels, 3 shown' bug)")
        check(s.agents["A1"]?.desc == "Build stencil kit", "resumed agent keeps its description")

        // 3. Its finish arrives only as a task notice in the transcript (no SubagentStop).
        m.tailTranscripts()   // catch up to the end first
        append(tp, [notice("A1", "completed")])
        m.tailTranscripts()
        check(s.agents["A1"]?.ended != nil, "task notice in the transcript finishes the agent")

        // 4. Background command.
        ev(m, "PreToolUse", sid, ["tool_name": "Bash", "tool_use_id": "t3", "tool_input": ["command": "sleep 480", "description": "Keep-awake timer", "run_in_background": true]])
        ev(m, "PostToolUse", sid, ["tool_name": "Bash", "tool_use_id": "t3", "tool_input": ["command": "sleep 480", "description": "Keep-awake timer", "run_in_background": true],
                                   "tool_response": ["stdout": "", "backgroundTaskId": "B1"]])
        ev(m, "Stop", sid, ["last_assistant_message": "Timer started."])
        check(s.effectivePhase == .agents && s.waitingOn == "1 command", "background command keeps the chat running: \(s.waitingOn)")
        append(tp, [notice("B1", "completed")])
        m.tailTranscripts()
        check(s.runningTasks.isEmpty && s.effectivePhase == .done, "command's task notice ends it")

        // 5. A subagent that never reports back times out.
        ev(m, "PreToolUse", sid, ["tool_name": "Agent", "tool_use_id": "t4", "tool_input": ["description": "Lost helper"]])
        ev(m, "SubagentStart", sid, ["agent_id": "A2", "agent_type": "camden"])
        ev(m, "PostToolUse", sid, ["tool_name": "Agent", "tool_use_id": "t4", "tool_input": ["description": "Lost helper"],
                                   "tool_response": ["status": "async_launched", "agentId": "A2"]])
        ev(m, "Stop", sid, [:])
        m.checkLiveness(s, now: Date().addingTimeInterval(5 * 60))
        check(s.agents["A2"]?.ended == nil, "quiet for 5 min: still counted as running")
        m.checkLiveness(s, now: Date().addingTimeInterval(11 * 60))
        check(s.agents["A2"]?.endReason == "lost" && s.effectivePhase == .done, "quiet for 11 min: no longer running")

        // 6. Chat restarted: what it ran in the background died with it.
        ev(m, "PreToolUse", sid, ["tool_name": "Agent", "tool_use_id": "t5", "tool_input": ["description": "Helper 3"]])
        ev(m, "SubagentStart", sid, ["agent_id": "A3", "agent_type": "tommy"])
        ev(m, "PostToolUse", sid, ["tool_name": "Agent", "tool_use_id": "t5", "tool_input": ["description": "Helper 3"], "tool_response": ["status": "async_launched", "agentId": "A3"]])
        ev(m, "SessionStart", sid, ["source": "compact"])
        check(s.agents["A3"]?.ended == nil, "compaction keeps background agents")
        ev(m, "SessionStart", sid, ["source": "resume"])
        check(s.agents["A3"]?.endReason == "chat restarted", "restart ends them")

        // 7. Foreground (normal) agent: done when its tool returns.
        ev(m, "PreToolUse", sid, ["tool_name": "Agent", "tool_use_id": "t6", "tool_input": ["description": "Quick look"]])
        ev(m, "SubagentStart", sid, ["agent_id": "A4", "agent_type": "Explore"])
        check(s.agents["A4"]?.desc == "Quick look", "agent description matched from its launch")
        ev(m, "PostToolUse", sid, ["tool_name": "Agent", "tool_use_id": "t6", "tool_input": ["description": "Quick look"], "tool_response": ["status": "completed", "agentId": "A4"]])
        check(s.agents["A4"]?.ended != nil, "foreground agent finished when the tool returned")

        // 8. Two chats: the overall status is the most active one.
        ev(m, "UserPromptSubmit", "chat-2", ["prompt": "hi"])
        ev(m, "PreToolUse", "chat-2", ["tool_name": "Bash", "tool_use_id": "c2", "tool_input": ["command": "ls"]])
        check(m.globalPhase == .working, "WORKING chat outranks a DONE chat")

        // 9. Brio screen control (safari-control reads its steps from action.json next to it).
        let tools = root + "/screen-tools"
        try? fm.createDirectory(atPath: tools, withIntermediateDirectories: true)
        func steps(_ list: [String]) { fm.createFile(atPath: tools + "/action.json", contents: try! JSONSerialization.data(withJSONObject: list.map { ["do": $0] })) }
        let cmd = "\"" + tools + "/safari-control\""
        steps(["activate", "click"]);  check(ToolKind.screen("Bash", input: ["command": cmd]).kind == .takeover, "safari-control click = takes the screen")
        steps(["type"]);               check(ToolKind.screen("Bash", input: ["command": cmd]).kind == .takeover, "safari-control type = takes the screen")
        steps(["read", "status"]);     check(ToolKind.screen("Bash", input: ["command": cmd]).kind == .observe, "safari-control read = only watching")
        steps(["js"]);                 check(ToolKind.screen("Bash", input: ["command": cmd]).kind == .appControl, "safari-control js = operating Safari, no mouse")
        check(ToolKind.screen("Bash", input: ["command": "screencapture -x -o -l 123 /tmp/a.png"]).kind == .observe, "screencapture = watching")
        check(ToolKind.screen("Bash", input: ["command": "osascript -e 'tell application \"System Events\" to keystroke \"a\"'"]).kind == .takeover, "System Events keystroke = takes the screen")
        check(ToolKind.screen("Bash", input: ["command": "osascript -e 'tell application \"Safari\" to get URL of front document'"]).kind == .appControl, "Safari AppleScript = operating app")
        check(ToolKind.screen("Bash", input: ["command": "git status"]).kind == .shell, "ordinary command stays a command")
        if m.settings.gateEnabled {
            steps(["click"])
            var answer: String?
            m.ingest(["hook_event_name": "PreToolUse", "session_id": "chat-3", "cwd": "/Users/test/p", "tool_name": "Bash", "tool_use_id": "g1",
                      "tool_input": ["command": cmd, "description": "Click Save in Modeler"]]) { answer = $0 }
            check(m.gates.count == 1 && answer == nil, "Brio click is held for the countdown (warning shown)")
            m.resolveGate(proceed: false)
            check(answer?.contains("\"deny\"") == true, "BLOCK sends Brio a deny answer")
        } else {
            print("SKIP  gate test (warning switched off in settings)")
        }

        // 10. Enchanté: read from its transcript files.
        let ed = root + "/enchante"
        try? fm.createDirectory(atPath: ed, withIntermediateDirectories: true)
        m.enchanteRunning = { true }
        let ep = ed + "/E1.jsonl"
        append(ep, [["type": "ai-title", "aiTitle": "camunda stencils", "sessionId": "E1"],
                    ["type": "user", "cwd": "/Users/test", "timestamp": "2026-12-11T15:00:00.000Z", "message": ["content": "Make a stencil"]],
                    ["type": "assistant", "cwd": "/Users/test", "stop_reason": "tool_use", "timestamp": "2026-12-11T15:00:05.000Z",
                     "message": ["content": [["type": "tool_use", "id": "e1", "name": "native-tools___bash", "input": ["command": "ls ~/Desktop"]]]]]])
        m.scanEnchante()
        let e = m.sessions["enchante-E1"]
        check(e?.app == "Enchanté" && e?.chatTitle == "camunda stencils", "Enchanté chat found, titled from its log")
        check(e?.phase == .working, "Enchanté chat running a command shows WORKING")
        append(ep, [["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "e1", "content": "ok"]]]],
                    ["type": "assistant", "stop_reason": "end_turn", "message": ["content": [["type": "text", "text": "Done, here it is."]]]]])
        m.scanEnchante()
        check(e?.phase == .done && e?.lastMessage == "Done, here it is.", "Enchanté reply finished shows DONE")
        append(ep, [["type": "user", "message": ["content": "again"]]])
        m.scanEnchante()
        m.enchanteRunning = { false }
        m.scanEnchante()
        check(e?.phase == .done, "Enchanté quit mid-reply: not left running")

        // 11. Claude in Chrome: Claude Code's Chrome tools, and the extension's own side panel (debugging bar).
        let cc = ToolKind.chromePrefix
        check(ToolKind.screen(cc + "computer", input: ["action": "left_click"]).kind == .chrome, "Chrome click = using Chrome")
        check(ToolKind.screen(cc + "computer", input: ["action": "screenshot"]).kind == .browser, "Chrome screenshot = only browsing")
        check(ToolKind.screen(cc + "read_page", input: [:]).kind == .browser, "Chrome read_page = only browsing")
        check(ToolKind.screen(cc + "browser_batch", input: ["actions": [["name": "computer", "input": ["action": "screenshot"]]]]).kind == .browser,
              "Chrome batch of screenshots = only browsing")
        check(ToolKind.screen(cc + "browser_batch", input: ["actions": [["name": "computer", "input": ["action": "type", "text": "hi"]]]]).kind == .chrome,
              "Chrome batch that types = using Chrome")
        check(ToolKind.screen("mcp__Claude_Browser__computer", input: ["action": "left_click"]).kind == .browser, "built-in browser pane stays browsing")
        check(ChromeBar.matches("\u{201C}Claude\u{201D} started debugging this browser"), "debugging bar text recognised")
        var first: String?
        ev(m, "UserPromptSubmit", "chat-4", ["prompt": "list it on ebay"])
        m.ingest(["hook_event_name": "PreToolUse", "session_id": "chat-4", "cwd": "/Users/test/p", "tool_name": cc + "computer", "tool_use_id": "c1",
                  "tool_input": ["action": "left_click", "action_summary": "Opens the Filters menu"]]) { first = $0 }
        let c4 = m.sessions["chat-4"]!
        check(m.chrome.active && m.chrome.sessionId == "chat-4", "Chrome stint starts on the first Chrome action")
        check(c4.phase == .chrome && m.globalPhase == .chrome, "chat shows USING CHROME")
        check(m.chrome.detail == "Opens the Filters menu", "Chrome action described by its summary")
        check(m.settings.chromeLead > 0 ? first == nil : first == "", "first Chrome action of a stint is held for the heads-up")
        ev(m, "PostToolUse", "chat-4", ["tool_name": cc + "computer", "tool_use_id": "c1", "tool_input": ["action": "left_click"]])
        var second: String?
        m.ingest(["hook_event_name": "PreToolUse", "session_id": "chat-4", "cwd": "/Users/test/p", "tool_name": cc + "navigate", "tool_use_id": "c2",
                  "tool_input": ["url": "https://example.com"]]) { second = $0 }
        check(second == "", "later Chrome actions in the stint run at once")
        ev(m, "PostToolUse", "chat-4", ["tool_name": cc + "navigate", "tool_use_id": "c2", "tool_input": [:]])
        ev(m, "Stop", "chat-4", ["last_assistant_message": "Listed."])
        _ = m.chromeTick(Date())
        check(!m.chrome.active, "Claude Code reply finished = Chrome free at once")
        m.chromeBar = true
        _ = m.chromeTick(Date())
        check(m.sessions[Monitor.chromeSid] == nil, "debugging bar from Claude Code's own Chrome use is not the side panel")
        ev(m, "PreToolUse", "chat-4", ["cwd": "/Users/test/p", "tool_name": cc + "form_input", "tool_use_id": "c3", "tool_input": ["value": "x"]])
        ev(m, "PostToolUse", "chat-4", ["tool_name": cc + "form_input", "tool_use_id": "c3", "tool_input": [:]])
        _ = m.chromeTick(Date().addingTimeInterval(m.settings.chromeHold + 1))
        check(!m.chrome.active, "Chrome stint ends after a quiet spell")
        if m.settings.chromeWatch {
            m.lastHookChrome = .distantPast
            _ = m.chromeTick(Date())
            let ext = m.sessions[Monitor.chromeSid]
            check(m.chrome.active && ext?.phase == .chrome, "debugging bar with no Claude Code Chrome use = side panel driving Chrome")
            m.chromeBar = false
            _ = m.chromeTick(Date().addingTimeInterval(5))
            check(!m.chrome.active && ext?.phase == .done, "side panel done when the bar goes away")
            // The panel itself: "Claude is responding" before any action → heads-up; a running tool → using; finished → done at once.
            m.chromePanel = ChromeReading(bar: false, panelSeen: true, responding: true, tool: "")
            _ = m.chromeTick(Date())
            check(m.chrome.active && m.chromeTitle == "CLAUDE IN CHROME IS STARTING", "panel responding, no action yet = heads-up")
            m.chromePanel = ChromeReading(bar: false, panelSeen: true, responding: true, tool: "Batch — 2 actions")
            _ = m.chromeTick(Date())
            check(m.chromeTitle == "CLAUDE IS USING CHROME" && m.chrome.detail == "Batch — 2 actions", "panel tool running = using Chrome")
            m.chromeBar = true
            m.chromePanel = ChromeReading(bar: true, panelSeen: true, responding: false, tool: "")
            _ = m.chromeTick(Date().addingTimeInterval(1))
            check(!m.chrome.active, "panel finished = Chrome free at once, though the debugging bar lingers")
            m.chromeBar = false; m.chromePanel = ChromeReading()
        } else {
            print("SKIP  side-panel test (Chrome watching switched off in settings)")
        }

        // 12. Brio driving Safari from inside scripts (Camden's Web Modeler push) and AppleScript files; the app heads-up.
        let wm = root + "/skill dir/web_modeler"
        try? fm.createDirectory(atPath: wm, withIntermediateDirectories: true)
        fm.createFile(atPath: wm + "/open_own.applescript", contents: Data("""
            on run argv
            \ttell application "Safari"
            \t\tmake new document with properties {URL:item 1 of argv}
            \tend tell
            end run
            """.utf8))
        fm.createFile(atPath: wm + "/push_wm.py", contents: Data("""
            import os, subprocess
            HERE = os.path.dirname(os.path.abspath(__file__))
            RUN_OWN = os.path.join(HERE, 'open_own.applescript')
            subprocess.run(['osascript', RUN_OWN, 'https://example.com'])
            """.utf8))
        fm.createFile(atPath: wm + "/typer.py", contents: Data("""
            import subprocess
            subprocess.run(['osascript', '-e', 'tell application "System Events" to keystroke "v" using command down'])
            """.utf8))
        fm.createFile(atPath: wm + "/plain.py", contents: Data("print('hello')\n".utf8))
        let push = "cd \"\(wm)\" && /usr/bin/python3 push_wm.py --file x.bpmn"
        let ph = ToolKind.screen("Bash", input: ["command": push])
        check(ph.kind == .appControl && ph.app == "Safari" && ph.script, "Camden's push script = using Safari (\(ph.note))")
        check(ToolKind.screen("Bash", input: ["command": "/usr/bin/python3 push_wm.py"], cwd: wm).app == "Safari", "script found from the chat's folder")
        check(ToolKind.screen("Bash", input: ["command": "osascript \"\(wm)/open_own.applescript\" https://x"]).app == "Safari", "osascript file.applescript = using Safari")
        check(ToolKind.screen("Bash", input: ["command": "python3 \"\(wm)/typer.py\""]).kind == .takeover, "script that types keys = takes the screen")
        check(ToolKind.screen("Bash", input: ["command": "/usr/bin/python3 \"\(wm)/plain.py\""]).kind == .shell, "ordinary script stays a command")
        check(ToolKind.screen("Bash", input: ["command": "cd \"\(wm)\" && cat push_wm.py && git add push_wm.py"]).kind == .shell, "reading a script doesn't run it")
        check(ToolKind.screen("Bash", input: ["command": "grep -rn -E \"safari-control|osascript|tell application\" ."]).kind == .shell, "searching for the words isn't using Safari")
        check(ToolKind.screen("Bash", input: ["command": "cd \"\(wm)\" && osascript \"$PWD/open_own.applescript\" u"]).app == "Safari", "$PWD in the path is filled in")
        check(ToolKind.screen("Bash", input: ["command": "D=\"\(wm)\" && osascript \"$D/open_own.applescript\" u"]).app == "Safari", "a variable set earlier is filled in")
        check(ToolKind.screen("Bash", input: ["command": "cat > notes.md <<'EOF'\nosascript -e 'tell application \"Safari\" to activate'\n\(tools)/safari-control\nEOF\nls"]).kind == .shell,
              "text written into a file (here-document) isn't run")
        check(ToolKind.screen("Bash", input: ["command": "cat > a.js <<'EOF'\nx\nEOF\nosascript -e 'tell application \"Safari\" to activate'"]).app == "Safari",
              "the command after a here-document is still seen")
        steps(["js"])
        check(ToolKind.screen("Bash", input: ["command": "zsh -c '\(cmd)'"]).kind == .appControl, "safari-control inside zsh -c still seen")
        var held: String?
        ev(m, "UserPromptSubmit", "chat-5", ["prompt": "push the flow"])
        m.ingest(["hook_event_name": "PreToolUse", "session_id": "chat-5", "cwd": wm, "tool_name": "Bash", "tool_use_id": "p1",
                  "tool_input": ["command": push, "description": "Push Concealed Shortage version 18"]]) { held = $0 }
        if m.settings.appWarn {
            check(m.appUse.active && m.appUse.app == "Safari" && m.appTitle.hasSuffix("USE SAFARI"), "push starts a Safari heads-up: \(m.appTitle)")
            check(m.settings.appLead > 0 ? held == nil : held == "", "first app action of a stint waits for the heads-up")
            check(m.appUse.limit > 600, "a script may run for minutes without counting as lost")
            m.appUse.armingUntil = nil
            check(m.appTitle == "CLAUDE IS USING SAFARI", "then: CLAUDE IS USING SAFARI")
            _ = m.appUseTick(Date().addingTimeInterval(200))
            check(m.appUse.active, "still Safari's while the 3-minute push runs")
            ev(m, "PostToolUse", "chat-5", ["tool_name": "Bash", "tool_use_id": "p1", "tool_input": ["command": push]])
            var again: String?
            m.ingest(["hook_event_name": "PreToolUse", "session_id": "chat-5", "cwd": wm, "tool_name": "Bash", "tool_use_id": "p2",
                      "tool_input": ["command": push]]) { again = $0 }
            check(again == "", "later app actions in the stint run at once")
            ev(m, "PostToolUse", "chat-5", ["tool_name": "Bash", "tool_use_id": "p2", "tool_input": ["command": push]])
            _ = m.appUseTick(Date().addingTimeInterval(5))
            check(m.appUse.active, "short pause between steps: still Safari's")
            _ = m.appUseTick(Date().addingTimeInterval(m.settings.appHold + 1))
            check(!m.appUse.active && m.appUse.returnedApp == "Safari", "quiet spell: Safari is yours again")
            // A subagent (Camden) running safari-control js steps.
            ev(m, "PreToolUse", "chat-5", ["agent_id": "CAM", "agent_type": "camden", "tool_name": "Bash", "tool_use_id": "j1",
                                           "tool_input": ["command": cmd, "description": "Read the diagram"]])
            check(m.appUse.active && m.appUse.app == "Safari", "Camden's js step = using Safari")
            ev(m, "PostToolUse", "chat-5", ["agent_id": "CAM", "tool_name": "Bash", "tool_use_id": "j1", "tool_input": ["command": cmd]])
            ev(m, "SubagentStop", "chat-5", ["agent_id": "CAM", "agent_type": "camden"])
            ev(m, "Stop", "chat-5", ["last_assistant_message": "Pushed."])
            _ = m.appUseTick(Date())
            check(!m.appUse.active, "reply finished = Safari free at once")
        } else {
            print("SKIP  app heads-up test (switched off in settings)")
        }

        // Autodesk Fusion through its MCP server: the fusion_mcp_* tools and scripts that call 127.0.0.1:27182.
        let fx = "mcp__Autodesk_Fusion__fusion_mcp_"
        let fe = ToolKind.screen(fx + "execute", input: ["featureType": "script", "object": ["script": "def run(_): pass"]])
        check(fe.kind == .appControl && fe.app == Fusion.app && fe.script, "Fusion execute = using Fusion (\(fe.note))")
        check(ToolKind.screen("mcp__fusion__fusion_mcp_update", input: ["operation": "undo"]).app == Fusion.app, "Fusion undo, other prefix = using Fusion")
        check(ToolKind.screen(fx + "read", input: ["queryType": "screenshot"]).kind == .appControl, "Fusion screenshot = using Fusion")
        check(ToolKind.screen(fx + "read", input: ["queryType": "apiDocumentation", "searchPattern": "x"]).kind == .mcp, "Fusion API docs lookup = not using Fusion")
        check(ToolKind.screen("mcp__other__fusion_notes", input: [:]).kind == .mcp, "other MCP tools stay MCP")
        fm.createFile(atPath: wm + "/fusion_mcp_bridge.py", contents: Data("""
            URL = "http://127.0.0.1:27182/mcp"
            def call(name, args): pass
            """.utf8))
        fm.createFile(atPath: wm + "/run_pipeline.sh", contents: Data("python3 -I scripts/fusion_mcp_bridge.py exec export.py\n".utf8))
        let br = ToolKind.screen("Bash", input: ["command": "cd \"\(wm)\" && python3 -I fusion_mcp_bridge.py exec build.py"])
        check(br.kind == .appControl && br.app == Fusion.app && br.script, "bridge exec = using Fusion (\(br.note))")
        check(ToolKind.screen("Bash", input: ["command": "python3 -I \"\(wm)/fusion_mcp_bridge.py\" read '{\"queryType\":\"apiDocumentation\",\"searchPattern\":\"^addTangent$\"}'"]).kind == .shell,
              "bridge docs lookup = not using Fusion")
        check(ToolKind.screen("Bash", input: ["command": "\"\(wm)/run_pipeline.sh\""]).app == Fusion.app, "pipeline that calls the bridge = using Fusion")
        if m.settings.appWarn {
            ev(m, "UserPromptSubmit", "chat-6", ["prompt": "add a fillet"])
            ev(m, "PreToolUse", "chat-6", ["tool_name": fx + "execute", "tool_use_id": "f1",
                                           "tool_input": ["featureType": "script", "object": ["script": "def run(_): pass"]]])
            m.appUse.armingUntil = nil
            check(m.appUse.active && m.appTitle == "CLAUDE IS USING AUTODESK FUSION", "Fusion MCP call starts the heads-up: \(m.appTitle)")
            _ = m.appUseTick(Date().addingTimeInterval(200))
            check(m.appUse.active, "still Fusion's while a long script runs")
            ev(m, "PostToolUse", "chat-6", ["tool_name": fx + "execute", "tool_use_id": "f1"])
            ev(m, "Stop", "chat-6", ["last_assistant_message": "Done."])
            _ = m.appUseTick(Date())
            check(!m.appUse.active && m.appUse.returnedApp == Fusion.app, "reply finished = Fusion is yours again")
        }
        m.beginControl(m.session("chat-6"), "computer·left_click", "")
        let posted = m.control.lastPost
        ev(m, "PreToolUse", "chat-6", ["tool_name": fx + "update", "tool_use_id": "f2", "tool_input": ["operation": "undo"]])
        ev(m, "PostToolUse", "chat-6", ["tool_name": fx + "update", "tool_use_id": "f2"])
        check(m.control.inflight == 1 && m.control.lastPost == posted, "an app action finishing leaves the screen takeover's count and timing alone")
        m.endControl()

        print("\(count - failures)/\(count) passed")
        try? fm.removeItem(atPath: root)
        return failures == 0 ? 0 : 1
    }
}

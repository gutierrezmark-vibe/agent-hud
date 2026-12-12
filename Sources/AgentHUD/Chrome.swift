import AppKit
import ApplicationServices
import Foundation

/// Claude acting in the person's real Chrome, from either of two places:
///  - a Claude Code chat calling the Claude in Chrome tools (mcp__claude-in-chrome__*): seen through hooks, before each
///    action runs, so the HUD can say "about to" and hold the first action of a stint for a moment;
///  - the Claude in Chrome extension's own side panel: it sends no hooks. The HUD reads the panel through Accessibility:
///    "Claude is responding" + a Stop button when a task starts (a second or two before its first action), a tool button
///    "… running" while it acts, "Claude finished the response" when done. While the extension drives a tab, Chrome also
///    shows its "“Claude” started debugging this browser" bar (it lingers ~25 s after the last action): used when the
///    panel can't be read.
/// Chrome actions don't move the real mouse (they go to the tab through the debugger), so there is no countdown gate:
/// the HUD warns, shows a pill and a violet edge, and says when Chrome is free again.
struct ChromeState {
    var active = false
    /// The chat driving Chrome (a Claude Code session id, or Monitor.chromeSid for the extension's side panel).
    var sessionId: String?
    var since: Date?
    var lastActivity = Date.distantPast
    var inflight = 0
    var label = ""
    var detail = ""
    /// Heads-up shown until this time before the first action of a stint runs.
    var armingUntil: Date?
    var returnedAt: Date?
}

extension ToolKind {
    static let chromePrefix = "mcp__claude-in-chrome__"
    /// Claude in Chrome tools that change a page or the tabs (the rest only read).
    static let chromeActs: Set<String> = ["computer", "form_input", "navigate", "file_upload", "upload_image", "javascript_tool",
                                          "browser_batch", "tabs_create_mcp", "tabs_close_mcp", "resize_window"]
    /// `computer` actions that only look.
    static let chromeLooks: Set<String> = ["screenshot", "zoom", "wait"]

    /// .chrome or .browser for a Claude in Chrome tool, looking at the actions it will run.
    static func chromeKind(_ name: String, _ input: [String: Any]) -> ToolKind {
        let tool = String(name.dropFirst(chromePrefix.count))
        guard chromeActs.contains(tool) else { return .browser }
        func looks(_ i: [String: Any]) -> Bool { chromeLooks.contains(i["action"] as? String ?? "") }
        if tool == "computer", looks(input) { return .browser }
        if tool == "browser_batch", let acts = input["actions"] as? [[String: Any]], !acts.isEmpty,
           acts.allSatisfy({ a in
               let n = (a["name"] as? String ?? "").replacingOccurrences(of: chromePrefix, with: "")
               let i = a["input"] as? [String: Any] ?? [:]
               return !chromeActs.contains(n) || (n == "computer" && looks(i))
           }) { return .browser }
        return .chrome
    }
}

/// What Chrome's windows show about the extension, read through Accessibility.
struct ChromeReading: Equatable {
    /// "“Claude” started debugging this browser" bar.
    var bar = false
    /// A Claude side panel was found (and read).
    var panelSeen = false
    /// A side panel says "Claude is responding" / shows "Stop response".
    var responding = false
    /// The tool the panel shows as running ("Batch — 2 actions running" → "Batch — 2 actions"), "" when none.
    var tool = ""
}

enum ChromeBar {
    static let bundleIds = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.google.Chrome.dev"]

    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's own prompt to allow AgentHUD in Privacy & Security › Accessibility.
    static func askForAccess() {
        let opt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([opt: true] as CFDictionary)
    }

    /// Reads every Chrome window. Call off the main thread.
    static func read() -> ChromeReading {
        var r = ChromeReading()
        guard trusted else { return r }
        let apps = NSWorkspace.shared.runningApplications.filter { bundleIds.contains($0.bundleIdentifier ?? "") }
        for app in apps {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.5)
            for w in children(root) where role(w) == kAXWindowRole as String {
                var budget = 800
                search(w, depth: 0, budget: &budget, into: &r)
            }
        }
        return r
    }

    private static func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }
    private static func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private static func text(_ e: AXUIElement) -> String {
        for a in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if let v = attr(e, a) as? String, !v.isEmpty { return v }
        }
        return ""
    }

    /// The bar is in the window's own controls, a few levels down. Web pages (AXWebArea) are skipped, except the
    /// Claude side panel ("Claude for Chrome"), which is read in full.
    private static func search(_ e: AXUIElement, depth: Int, budget: inout Int, into r: inout ChromeReading) {
        budget -= 1
        guard depth < 16, budget > 0 else { return }
        let ro = role(e)
        if ro == "AXWebArea" {
            if text(e).contains("Claude for Chrome") {
                r.panelSeen = true
                var b = 4000
                readPanel(e, depth: 0, budget: &b, into: &r)
            }
            return
        }
        if ro == kAXStaticTextRole as String, matches(text(e)) { r.bar = true }
        for c in children(e) { search(c, depth: depth + 1, budget: &budget, into: &r) }
    }

    private static func readPanel(_ e: AXUIElement, depth: Int, budget: inout Int, into r: inout ChromeReading) {
        budget -= 1
        guard depth < 48, budget > 0 else { return }
        let ro = role(e)
        if ro == kAXButtonRole as String || ro == kAXStaticTextRole as String {
            let t = text(e)
            if t.count < 80 {
                if panelBusy(t) { r.responding = true }
                if ro == kAXButtonRole as String, let tool = runningTool(t) { r.tool = tool }
            }
        }
        for c in children(e) { readPanel(c, depth: depth + 1, budget: &budget, into: &r) }
    }

    /// The panel's own "a reply is in progress" signs.
    static func panelBusy(_ t: String) -> Bool { t == "Claude is responding" || t == "Stop response" }
    /// "Batch — 2 actions running" → "Batch — 2 actions" (a tool button while its tool runs).
    static func runningTool(_ t: String) -> String? {
        guard t.hasSuffix(" running") else { return nil }
        let name = String(t.dropLast(" running".count)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    static func matches(_ text: String) -> Bool { text.contains("Claude") && text.contains("debugging this browser") }
}

extension Monitor {
    static let chromeSid = "claude-in-chrome"

    /// A Claude Code chat is about to act in Chrome. Returns true when the hook's reply is held back (heads-up before
    /// the first action of a stint).
    func chromeAction(_ s: Session, _ label: String, _ detail: String, respond: @escaping (String) -> Void) -> Bool {
        let now = Date()
        lastHookChrome = now
        let starting = !chrome.active || chrome.sessionId != s.id
        if starting { beginChrome(s, label, detail, fromHook: true) }
        chrome.inflight += 1
        chrome.lastActivity = now
        chrome.label = label
        chrome.detail = detail
        let lead = settings.chromeLead
        guard starting, lead > 0, replay == nil else { return false }
        chrome.armingUntil = now.addingTimeInterval(lead)
        DispatchQueue.main.asyncAfter(deadline: .now() + lead) { [weak self] in
            self?.chrome.armingUntil = nil
            respond("")
            self?.notifyChanged()
        }
        return true
    }

    func chromeActionDone() {
        chrome.inflight = max(0, chrome.inflight - 1)
        chrome.lastActivity = Date()
    }

    func beginChrome(_ s: Session, _ label: String, _ detail: String, fromHook: Bool, acting: Bool = true) {
        let was = chrome.active
        chrome.active = true
        chrome.sessionId = s.id
        chrome.since = Date()
        chrome.lastActivity = Date()
        chrome.label = label
        chrome.detail = detail
        if was { return }
        sound("Tink")
        if fromHook {
            speak("Heads up. I'm about to use Chrome.", "screen", .urgent)
            push(s, nil, "CHROME", "chrome", "Claude is about to use Chrome", detail.isEmpty ? label : detail)
        } else if acting {
            speak("Claude in Chrome is using your browser.", "screen", .urgent)
            push(s, nil, "CHROME", "chrome", "Claude in Chrome is using your browser", "from the Chrome side panel")
        } else {
            speak("Heads up. Claude in Chrome is starting a task.", "screen", .urgent)
            push(s, nil, "CHROME", "chrome", "Claude in Chrome is starting a task", "from the Chrome side panel")
        }
    }

    func endChrome(note: String = "") {
        guard chrome.active else { return }
        let sid = chrome.sessionId
        chrome.active = false
        chrome.inflight = 0
        chrome.armingUntil = nil
        chrome.returnedAt = Date()
        if let sid, let s = sessions[sid] {
            if sid == Self.chromeSid {
                s.inflight.removeAll()
                s.setPhase(.done)
                s.lastEvent = Date()
            } else {
                s.inflight = s.inflight.filter { $0.value.kind != .chrome }
                s.recompute()
            }
            push(s, nil, "CHROME✓", "chrome", "Chrome is yours again", note)
        }
        sound("Pop")
        speak("Chrome is yours again.", "screen")
        notifyChanged()
    }

    /// The side-panel stand-in chat, created on first sight.
    func chromeExtensionSession() -> Session {
        if let s = sessions[Self.chromeSid] { return s }
        let s = Session(id: Self.chromeSid)
        s.app = "Claude in Chrome"
        s.label = "Claude in Chrome"
        s.chatTitle = "Chrome side panel"
        sessions[Self.chromeSid] = s
        return s
    }

    /// Called every tick: ends finished or quiet stints, and acts on what the Chrome watcher last saw.
    func chromeTick(_ now: Date) -> Bool {
        var dirty = false
        let p = chromePanel
        // The extension's side panel is working: it says so itself, or (panel not readable) Chrome's debugging bar is up
        // and no Claude Code chat has touched Chrome lately.
        let extBusy = settings.chromeWatch && (p.responding || (chromeBar && !p.panelSeen && now.timeIntervalSince(lastHookChrome) > 45))
        let extActing = !p.tool.isEmpty || chromeBar
        if extBusy {
            let s = chromeExtensionSession()
            s.lastEvent = now
            if !chrome.active || chrome.sessionId != Self.chromeSid {
                if chrome.active { endChrome() }
                s.toolCount += 1
                s.inflight["panel"] = Inflight(label: "Claude in Chrome", detail: "side panel", kind: .chrome, start: now)
                s.recompute()
                beginChrome(s, "Claude in Chrome", "side panel", fromHook: false, acting: extActing)
                if !extActing { chrome.armingUntil = .distantFuture }   // heads-up until its first action
                dirty = true
            }
            let detail = p.tool.isEmpty ? (extActing ? "driving your browser" : "starting a task") : p.tool
            if extActing, chrome.armingUntil != nil {
                chrome.armingUntil = nil
                push(s, nil, "CHROME", "chrome", "Claude in Chrome is using your browser", detail)
                dirty = true
            }
            if chrome.detail != detail { chrome.detail = detail; s.inflight["panel"] = Inflight(label: "Claude in Chrome", detail: detail, kind: .chrome, start: now); dirty = true }
            chrome.lastActivity = now
        }
        if chrome.active {
            let quiet = now.timeIntervalSince(chrome.lastActivity)
            if chrome.sessionId == Self.chromeSid {
                // The panel says it finished: done now (the debugging bar lingers ~25 s, so it isn't waited for).
                if !extBusy && quiet > 0.8 { endChrome(); dirty = true }
            } else {
                let s = chrome.sessionId.flatMap { sessions[$0] }
                let silent = s.map { now.timeIntervalSince($0.lastEvent) } ?? quiet
                if let s, [.done, .idle, .error, .ended].contains(s.phase), chrome.inflight == 0 { endChrome(); dirty = true }   // reply finished
                else if chrome.inflight == 0 && quiet > settings.chromeHold { endChrome(); dirty = true }
                else if chrome.inflight > 0 && silent > 60 { endChrome(note: "Chrome action never reported back (interrupted?)"); dirty = true }
            }
        }
        return dirty
    }

    /// Reads Chrome every 0.75 s, off the main thread (Accessibility calls can be slow).
    func startChromeWatch() {
        let q = DispatchQueue(label: "agenthud.chrome", qos: .utility)
        func poll() {
            q.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                guard let self else { return }
                let r = self.settings.chromeWatch ? ChromeBar.read() : ChromeReading()
                DispatchQueue.main.async {
                    if r.bar != self.chromeBar || r != self.chromePanel {
                        self.chromeBar = r.bar
                        self.chromePanel = r
                        self.notifyChanged()
                    }
                    poll()
                }
            }
        }
        poll()
    }

    /// What the pill and HUD panel say.
    var chromeTitle: String {
        guard chrome.active else { return "" }
        if chrome.armingUntil.map({ $0 > Date() }) == true {
            return chrome.sessionId == Self.chromeSid ? "CLAUDE IN CHROME IS STARTING" : "CLAUDE IS ABOUT TO USE CHROME"
        }
        return "CLAUDE IS USING CHROME"
    }

    var chromeSnapshot: [String: Any] {
        ["active": chrome.active, "executing": chrome.inflight > 0 || chrome.sessionId == Self.chromeSid, "title": chromeTitle,
         "panel": ["seen": chromePanel.panelSeen, "responding": chromePanel.responding, "tool": chromePanel.tool],
         "arming": chrome.armingUntil.map { $0 > Date() } ?? false,
         "since": chrome.since.map(ms) ?? 0, "lastActivity": ms(chrome.lastActivity), "label": chrome.label, "detail": chrome.detail,
         "session": chrome.sessionId.flatMap { sessions[$0]?.name } ?? "", "extension": chrome.sessionId == Self.chromeSid,
         "returnedAt": chrome.returnedAt.map(ms) ?? 0, "bar": chromeBar, "watch": settings.chromeWatch, "trusted": ChromeBar.trusted]
    }
}

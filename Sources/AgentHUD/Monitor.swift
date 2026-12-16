import AppKit
import CoreGraphics
import Foundation

// MARK: - Model

enum Phase: String {
    /// `agents`: the chat's own reply has finished, but subagents or background commands it started are still running.
    case idle, thinking, working, observing, browsing, chrome, operating, arming, control, waiting, compacting, agents, done, error, ended

    var priority: Int {
        switch self {
        case .arming: return 12
        case .control: return 11
        case .waiting: return 10
        case .operating, .chrome: return 9
        case .browsing: return 8
        case .working, .observing: return 7
        case .compacting, .agents: return 6
        case .thinking: return 5
        case .error: return 4
        case .done: return 3
        case .idle: return 2
        case .ended: return 1
        }
    }

    var title: String {
        switch self {
        case .idle: return "STANDBY"
        case .thinking: return "THINKING"
        case .working: return "WORKING"
        case .observing: return "WATCHING SCREEN"
        case .browsing: return "BROWSING"
        case .chrome: return "USING CHROME"
        case .operating: return "OPERATING APP"
        case .arming: return "TAKING CONTROL"
        case .control: return "IN CONTROL"
        case .waiting: return "NEEDS YOU"
        case .compacting: return "COMPACTING"
        case .agents: return "RUNNING"
        case .done: return "DONE"
        case .error: return "ERROR"
        case .ended: return "OFFLINE"
        }
    }
}

enum ToolKind: String {
    case takeover, appControl, observe, release, access, browser, chrome, agent, ask, plan, shell, edit, read, search, web, skill, mcp, other

    static let cu = "mcp__computer-use__"

    static func classify(_ name: String) -> ToolKind {
        if name.hasPrefix(cu) {
            switch String(name.dropFirst(cu.count)) {
            case "screenshot", "zoom", "app_screenshot", "app_zoom", "app_list_windows", "app_ax_find",
                 "list_apps", "list_granted_applications", "read_clipboard", "cursor_position", "list_displays", "wait":
                return .observe
            case "release_full_control", "app_release": return .release
            case "request_access", "request_full_control": return .access
            case "app_click", "app_type", "app_key", "app_scroll", "app_drag", "app_menu", "app_batch", "write_clipboard":
                return .appControl
            default:
                // computer_batch, clicks, typing, keys, scroll, request_full_control, open_application,
                // app_focus, switch_display, and anything new: assume it touches the screen.
                return .takeover
            }
        }
        if name.hasPrefix(chromePrefix) { return chromeKind(name, [:]) }
        if name.hasPrefix("mcp__Claude_Browser__") { return .browser }
        if Fusion.op(name) != nil { return .appControl }
        switch name {
        case "Bash", "BashOutput", "KillShell", "Monitor", "PowerShell", "TaskStop": return .shell
        case "Edit", "Write", "MultiEdit", "NotebookEdit": return .edit
        case "Read": return .read
        case "Grep", "Glob", "LS", "ToolSearch": return .search
        case "WebFetch", "WebSearch": return .web
        case "Agent", "Task": return .agent
        case "AskUserQuestion": return .ask
        case "ExitPlanMode", "EnterPlanMode": return .plan
        case "Skill", "Workflow": return .skill
        default: return name.hasPrefix("mcp__") ? .mcp : .other
        }
    }

    var phase: Phase {
        switch self {
        case .takeover: return .control
        case .appControl: return .operating
        case .observe: return .observing
        case .browser: return .browsing
        case .chrome: return .chrome
        case .ask, .access, .plan: return .waiting
        default: return .working
        }
    }

    var weight: Int { phase.priority }

    /// Like classify(_:), but also looks inside shell commands: Brio has no computer-use tools, it drives the screen with
    /// scripts (safari-control, screencapture, osascript, and scripts that run those). Returns the kind and a short note.
    static func classify(_ name: String, input: [String: Any], cwd: String? = nil) -> (kind: ToolKind, note: String) {
        let h = screen(name, input: input, cwd: cwd)
        return (h.kind, h.note)
    }

    /// classify(_:input:) with the app it works in and whether a whole script drives it.
    static func screen(_ name: String, input: [String: Any], cwd: String? = nil) -> ScreenHit {
        if name.hasPrefix(chromePrefix) { return ScreenHit(kind: chromeKind(name, input), note: "") }
        if let op = Fusion.op(name) { return Fusion.screen(op, input) }
        let k = classify(name)
        if k == .appControl {
            // Claude Code's own app tools (app_click, app_type …): the app they name, when they do.
            let app = ["app", "app_name", "appName", "application", "bundle_id"].lazy.compactMap { input[$0] as? String }.first ?? ""
            return ScreenHit(kind: k, note: "", app: app)
        }
        guard k == .shell, name == "Bash" || name == "PowerShell", let cmd = input["command"] as? String,
              let hit = ScreenScan.command(cmd, cwd: cwd) else { return ScreenHit(kind: k, note: "") }
        return hit
    }

    /// Steps of safari-control (~/.claude/screen-tools) that move the mouse, type, or bring Safari to the front.
    static let safariTouch: Set<String> = ["click", "doubleclick", "rightclick", "drag", "scroll", "type", "key", "activate"]
    /// Steps that act inside Safari without the mouse (accessibility press, JavaScript in a tab).
    static let safariApp: Set<String> = ["js", "press"]

    static func screenCommand(_ c: String, cwd: String? = nil) -> (kind: ToolKind, note: String)? {
        ScreenScan.command(c, cwd: cwd).map { ($0.kind, $0.note) }
    }

    /// The steps safari-control is about to run, from the action.json next to it (nil when it can't be read).
    static func safariSteps(_ command: String) -> [String]? {
        var dir = NSHomeDirectory() + "/.claude/screen-tools"
        // The tool's path: quoted ("…/safari-control" or '…/safari-control', may contain spaces) or plain.
        let quoted = command.range(of: #"["'][^"']*safari-control(?=["'])"#, options: .regularExpression)
        if let r = quoted ?? command.range(of: #"[^\s'"]*safari-control"#, options: .regularExpression) {
            var p = String(command[r]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if p.hasPrefix("~") { p = NSHomeDirectory() + p.dropFirst() }
            if p.hasPrefix("/") { dir = (p as NSString).deletingLastPathComponent }
        }
        guard let d = FileManager.default.contents(atPath: dir + "/action.json"),
              let j = try? JSONSerialization.jsonObject(with: d) else { return nil }
        let list = (j as? [[String: Any]]) ?? ((j as? [String: Any]).map { [$0] } ?? [])
        return list.map { $0["do"] as? String ?? "status" }
    }
}

struct Inflight {
    let label: String
    let detail: String
    let kind: ToolKind
    let start: Date
    /// Seconds it may run without reporting back before it counts as lost (0 = the usual rule).
    var limit: Double = 0
}

final class AgentInfo {
    let id: String
    var type: String
    var desc: String
    var started = Date()
    var ended: Date?
    /// Why it stopped counting as running: "" = finished normally; "stopped", "killed", "failed" (from the chat's own
    /// task notice), "chat restarted", "chat closed", or "lost" (no sign of life for a long time).
    var endReason = ""
    /// Last hook event from this agent, and its tools still in flight (tool_use_id -> start).
    var lastEvent = Date()
    var inflight: [String: Date] = [:]
    /// Started with run_in_background: the Agent tool returns at once while the agent keeps working.
    var background = false
    /// The agent's own transcript (written as it works); its modification time is a sign of life.
    var transcriptPath = ""
    var toolCount = 0
    var lastTool = ""
    var lastDetail = ""
    init(id: String, type: String, desc: String) { self.id = id; self.type = type; self.desc = desc }

    /// Marks it finished. Returns false if it already was.
    @discardableResult func finish(_ reason: String = "", at: Date = Date()) -> Bool {
        guard ended == nil else { return false }
        ended = at; endReason = reason; inflight.removeAll()
        return true
    }
    /// Running again (resumed with SendMessage, or it kept working after we gave up on it).
    func revive() {
        if ended != nil { started = Date() }
        ended = nil; endReason = ""; lastEvent = Date()
    }
}

/// A command started with run_in_background (Bash). It ends with a task notice in the chat's transcript.
final class BgTask {
    let id: String
    let label: String
    let started = Date()
    /// Seconds after which we stop counting it even without a notice.
    let limit: Double
    var ended: Date?
    var endReason = ""
    init(id: String, label: String, limit: Double) { self.id = id; self.label = label; self.limit = limit }
    @discardableResult func finish(_ reason: String = "", at: Date = Date()) -> Bool {
        guard ended == nil else { return false }
        ended = at; endReason = reason
        return true
    }
}

/// "2 agents", "1 agent + 1 command", "3 commands".
func waitingText(agents: Int, tasks: Int) -> String {
    var parts: [String] = []
    if agents > 0 { parts.append("\(agents) agent\(agents == 1 ? "" : "s")") }
    if tasks > 0 { parts.append("\(tasks) command\(tasks == 1 ? "" : "s")") }
    return parts.joined(separator: " + ")
}

final class Session {
    let id: String
    var cwd = ""
    var phase: Phase = .idle
    var phaseSince = Date()
    var inflight: [String: Inflight] = [:]
    let started = Date()
    var lastEvent = Date()
    var toolCount = 0
    var errorCount = 0
    var lastPrompt = ""
    var lastMessage = ""
    var waitReason = ""
    var permissionMode = ""
    var agents: [String: AgentInfo] = [:]
    var agentOrder: [String] = []
    var pendingAgentDescs: [String] = []
    var kindCounts: [String: Int] = [:]
    var history: [(Date, Phase)] = []
    var endedAt: Date?
    var effort = ""
    var lastPromptAt: Date?
    var lastNarration = ""
    var narrationAt: Date?
    // Transcript tail: Claude's plain-English chat text, read from the session's own JSONL file.
    var transcriptPath = ""
    var tailOffset: UInt64 = 0
    var tailBuffer = Data()
    var usage: [String: Any] = [:]     // context/model/cost from the agent-hud-usage mod
    var usageAt: Date?
    /// Tokens in context after the latest reply (input + cache read + cache write + output), read from the transcript.
    var tokens = 0
    var tokensModel = ""
    var tokensAt: Date?
    /// The chat's own title: a saved custom title, else the start of its first message (what the chat app's sidebar shows).
    var chatTitle = ""
    /// Background commands this chat started (Bash run_in_background).
    var tasks: [String: BgTask] = [:]
    var taskOrder: [String] = []
    /// Which app runs the chat: "Brio", "Claude Code", "Enchanté" … (from the transcript's entrypoint, or the source).
    var app = ""
    /// Shown instead of the folder name (Enchanté chats all run in the home folder).
    var label = ""
    /// The status as shown, tracked so the timeline records "waiting on agents" too.
    private(set) var shownPhase: Phase = .idle

    init(id: String) { self.id = id; history.append((Date(), .idle)) }

    var name: String {
        if !label.isEmpty { return label }
        let base = (cwd as NSString).lastPathComponent
        return base.isEmpty ? String(id.prefix(8)) : base
    }

    var runningAgents: [AgentInfo] { agentOrder.compactMap { agents[$0] }.filter { $0.ended == nil } }
    var runningTasks: [BgTask] { taskOrder.compactMap { tasks[$0] }.filter { $0.ended == nil } }
    /// "2 agents + 1 command" still running for this chat ("" when nothing is).
    var waitingOn: String { waitingText(agents: runningAgents.count, tasks: runningTasks.count) }

    /// The true status: a finished reply whose subagents or background commands are still going is not done.
    var effectivePhase: Phase {
        if [.done, .idle, .error].contains(phase), !runningAgents.isEmpty || !runningTasks.isEmpty { return .agents }
        return phase
    }

    func setPhase(_ p: Phase) {
        guard p != phase else { return }
        phase = p
        phaseSince = Date()
        syncShown()
    }

    /// Records a change of the shown status in the history (for the activity timeline).
    func syncShown() {
        let e = effectivePhase
        guard e != shownPhase else { return }
        shownPhase = e
        history.append((Date(), e))
        if history.count > 400 { history.removeFirst(history.count - 400) }
    }

    /// The chat process went away (or restarted): nothing it started can still be running.
    @discardableResult func endAll(_ reason: String) -> Int {
        var n = 0
        for a in runningAgents where a.finish(reason) { n += 1 }
        for t in runningTasks where t.finish(reason) { n += 1 }
        return n
    }

    /// Where Claude Code keeps a subagent's own transcript: <chat transcript without .jsonl>/subagents/agent-<id>.jsonl
    func subagentTranscript(_ agentId: String) -> String {
        guard transcriptPath.hasSuffix(".jsonl") else { return "" }
        return String(transcriptPath.dropLast(6)) + "/subagents/agent-\(agentId).jsonl"
    }

    /// Most significant tool in flight decides what we show.
    var topInflight: Inflight? { inflight.values.max { $0.kind.weight < $1.kind.weight || ($0.kind.weight == $1.kind.weight && $0.start < $1.start) } }

    func recompute() {
        if let t = topInflight {
            if t.kind.phase == .waiting { waitReason = t.detail.isEmpty ? t.label : t.detail }
            setPhase(t.kind.phase)
        } else if phase != .done && phase != .ended && phase != .error && phase != .idle {
            setPhase(.thinking)
        }
    }
}

final class Gate {
    let id: Int
    let sessionId: String
    let toolUseId: String
    let label: String
    let detail: String
    let started = Date()
    let full: Double
    var remaining: Double
    var userBusy = false
    var spokeBusy = false
    var respond: ((String) -> Void)?
    init(id: Int, sessionId: String, toolUseId: String, label: String, detail: String, full: Double, respond: @escaping (String) -> Void) {
        self.id = id; self.sessionId = sessionId; self.toolUseId = toolUseId; self.label = label; self.detail = detail
        self.full = full; self.remaining = full; self.respond = respond
    }
}

struct ControlState {
    var active = false
    var sessionId: String?
    var since: Date?
    var lastActivity = Date.distantPast
    var lastPost = Date.distantPast
    var inflight = 0
    var label = ""
    var detail = ""
    var returnedAt: Date?
}

struct Settings {
    private let d = UserDefaults.standard
    var gateEnabled: Bool { get { d.object(forKey: "gateEnabled") as? Bool ?? true } set { d.set(newValue, forKey: "gateEnabled") } }
    var countdown: Double { get { d.object(forKey: "countdown") as? Double ?? 3 } set { d.set(newValue, forKey: "countdown") } }
    var sounds: Bool { get { d.object(forKey: "sounds") as? Bool ?? true } set { d.set(newValue, forKey: "sounds") } }
    var overlay: Bool { get { d.object(forKey: "overlay") as? Bool ?? true } set { d.set(newValue, forKey: "overlay") } }
    /// Keep the HUD window above other apps' windows.
    var pinned: Bool { get { d.object(forKey: "pinned") as? Bool ?? false } set { d.set(newValue, forKey: "pinned") } }
    var toasts: Bool { get { d.object(forKey: "toasts") as? Bool ?? true } set { d.set(newValue, forKey: "toasts") } }
    /// Seconds after Claude's last screen action that we still treat the screen as Claude's.
    var holdSeconds: Double { get { d.object(forKey: "holdSeconds") as? Double ?? 20 } set { d.set(newValue, forKey: "holdSeconds") } }
    /// Watch Chrome for the Claude in Chrome extension driving it (needs Accessibility access).
    var chromeWatch: Bool { get { d.object(forKey: "chromeWatch") as? Bool ?? true } set { d.set(newValue, forKey: "chromeWatch") } }
    /// Heads-up before the first Chrome action of a stint runs (seconds, 0 = none).
    var chromeLead: Double { get { d.object(forKey: "chromeLead") as? Double ?? 1.5 } set { d.set(newValue, forKey: "chromeLead") } }
    /// Seconds after Claude's last Chrome action that Chrome still counts as Claude's.
    var chromeHold: Double { get { d.object(forKey: "chromeHold") as? Double ?? 15 } set { d.set(newValue, forKey: "chromeHold") } }
    /// Warn when Claude works in an app without the mouse (Safari by script, AppleScript): see AppUse.swift.
    var appWarn: Bool { get { d.object(forKey: "appWarn") as? Bool ?? true } set { d.set(newValue, forKey: "appWarn") } }
    /// Heads-up before the first app action of a stint runs (seconds, 0 = none).
    var appLead: Double { get { d.object(forKey: "appLead") as? Double ?? 1.5 } set { d.set(newValue, forKey: "appLead") } }
    /// Seconds after Claude's last app action that the app still counts as Claude's.
    var appHold: Double { get { d.object(forKey: "appHold") as? Double ?? 30 } set { d.set(newValue, forKey: "appHold") } }
}

struct FeedItem {
    let t: Date
    let sid: String
    let session: String
    let agent: String?
    var agentId: String? = nil
    let ev: String
    let kind: String
    let label: String
    let detail: String

    var json: [String: Any] {
        var o: [String: Any] = ["t": ms(t), "sid": sid, "session": session, "ev": ev, "kind": kind, "label": label, "detail": detail]
        if let agent { o["agent"] = agent }
        if let agentId { o["agentId"] = agentId }
        return o
    }
}

func ms(_ d: Date) -> Double { (d.timeIntervalSince1970 * 1000).rounded() }

/// Markdown → plain text for the HUD (bold, code ticks, link syntax, list bullets).
func clean(_ s: String) -> String {
    var t = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    t = t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
    t = t.replacingOccurrences(of: #"(?m)^\s*(#{1,6}|[-*]|\d+\.)\s+"#, with: "", options: .regularExpression)
    return t.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The person's own words from a prompt: drops a leading "[Context from …]" block that some chat apps prepend,
/// and returns "" for command / system messages that start with "<".
func promptText(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.hasPrefix("[Context from"), let r = t.range(of: "]\n\n") { t = String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
    return t.hasPrefix("<") ? "" : t
}

/// Context size after one assistant reply: everything the model read (input + cache read + cache write) plus what it wrote.
func usageTokens(_ d: [String: Any]) -> (tokens: Int, model: String)? {
    guard let m = d["message"] as? [String: Any], let u = m["usage"] as? [String: Any] else { return nil }
    let model = m["model"] as? String ?? ""
    if model == "<synthetic>" { return nil }
    let n = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"]
        .reduce(0) { $0 + ((u[$1] as? NSNumber)?.intValue ?? 0) }
    return n > 0 ? (n, model) : nil
}

/// The latest main-chat reply's usage, read from the last few MB of a transcript.
func transcriptLastUsage(_ path: String) -> (tokens: Int, model: String)? {
    guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? fh.close() }
    let size = (try? fh.seekToEnd()) ?? 0
    let start = size > 4 << 20 ? size - (4 << 20) : 0
    try? fh.seek(toOffset: start)
    guard let data = try? fh.readToEnd() else { return nil }
    for line in data.split(separator: 0x0A).reversed() where line.range(of: Data("\"usage\"".utf8)) != nil {
        guard let d = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              d["type"] as? String == "assistant", d["isSidechain"] as? Bool != true, let u = usageTokens(d) else { continue }
        return u
    }
    return nil
}

/// Finds a chat's title in its transcript: the last saved custom title, else its first real user message.
func transcriptTitle(_ path: String) -> String {
    guard let fh = FileHandle(forReadingAtPath: path) else { return "" }
    defer { try? fh.close() }
    let size = (try? fh.seekToEnd()) ?? 0
    try? fh.seek(toOffset: 0)
    // Whole file when it is a sensible size (custom titles can be anywhere); otherwise just the start.
    let data = (try? fh.read(upToCount: Int(size <= 64 << 20 ? size : 4 << 20))) ?? Data()
    func line(around r: Range<Data.Index>) -> Data {
        let a = data[..<r.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
        let b = data[r.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
        return data.subdata(in: a..<b)
    }
    if let r = data.range(of: Data("\"customTitle\":\"".utf8), options: .backwards),
       let o = try? JSONSerialization.jsonObject(with: line(around: r)) as? [String: Any],
       let t = o["customTitle"] as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty {
        return oneLine(t, 80)
    }
    var start = data.startIndex, n = 0
    while start < data.endIndex, n < 600 {
        let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
        let l = data.subdata(in: start..<end)
        start = end < data.endIndex ? data.index(after: end) : end
        n += 1
        guard l.range(of: Data("\"type\":\"user\"".utf8)) != nil,
              let o = try? JSONSerialization.jsonObject(with: l) as? [String: Any],
              o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
              let msg = o["message"] as? [String: Any] else { continue }
        var text = msg["content"] as? String ?? ""
        if let blocks = msg["content"] as? [[String: Any]] {
            text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        let t = promptText(text)
        if !t.isEmpty { return oneLine(t, 80) }
    }
    return ""
}

/// Which app a Claude Code transcript came from, from its "entrypoint" field (first few hundred KB).
func transcriptApp(_ path: String) -> String {
    guard let fh = FileHandle(forReadingAtPath: path) else { return "" }
    defer { try? fh.close() }
    guard let data = try? fh.read(upToCount: 512 << 10), let s = String(data: data, encoding: .utf8) ?? String(data: data.prefix(256 << 10), encoding: .ascii),
          let r = s.range(of: #""entrypoint":"([^"]+)""#, options: .regularExpression) else { return "" }
    let v = s[r].replacingOccurrences(of: #""entrypoint":""#, with: "", options: .regularExpression).replacingOccurrences(of: "\"", with: "")
    return appName(entrypoint: v)
}

/// "cli" is the Claude Code terminal app; "sdk-ts" is an app built on the Claude Code SDK (on this Mac, Brio).
func appName(entrypoint v: String) -> String {
    switch v {
    case "cli": return "Claude Code"
    case "sdk-ts": return "Brio"
    case "sdk-py", "sdk-cli": return "SDK app"
    case "claude-desktop", "claude-vscode": return "Claude app"
    default: return v
    }
}

func oneLine(_ s: String, _ max: Int = 110) -> String {
    let flat = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
        .trimmingCharacters(in: .whitespaces)
    return flat.count > max ? String(flat.prefix(max - 1)) + "…" : flat
}

/// Seconds since the person last touched mouse, trackpad or keyboard. Needs no permissions.
func secondsSinceUserInput() -> Double {
    let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
                                .rightMouseDragged, .scrollWheel, .keyDown, .flagsChanged]
    return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 999
}

// MARK: - Monitor

final class Monitor {
    var settings = Settings()
    var sessions: [String: Session] = [:]
    private(set) var feed: [FeedItem] = []
    private(set) var gates: [Gate] = []
    private(set) var control = ControlState()
    /// Claude acting in the person's Chrome (see Chrome.swift).
    var chrome = ChromeState()
    /// The extension's "started debugging this browser" bar is showing.
    var chromeBar = false
    /// The Claude side panel as last read (see ChromeBar.read).
    var chromePanel = ChromeReading()
    /// Last time a Claude Code chat used a Claude in Chrome tool.
    var lastHookChrome = Date.distantPast
    /// Claude working in an app without the mouse (see AppUse.swift).
    var appUse = AppUseState()
    private var gateSeq = 0
    private var changePending = false
    private var timer: Timer?
    private var lastTick = Date()
    private var lastLiveness = Date()
    /// No sounds (self-test).
    var muted = false
    var eventCount = 0

    var onChange: (() -> Void)?
    var onFeed: ((FeedItem) -> Void)?
    /// (text, category, priority) for the voice.
    var onSpeak: ((String, String, Voice.Priority) -> Void)?
    func speak(_ t: String, _ cat: String, _ p: Voice.Priority = .normal) { if replay == nil { onSpeak?(t, cat, p) } }

    private var tailTimer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
        tailTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.tailTranscripts()
            self.tailRounds += 1
            if self.tailRounds % 2 == 0 { self.scanEnchante() }
        }
    }

    // Enchanté (no hooks): its transcripts are read directly, see Enchante.swift.
    var enchanteDir = Monitor.enchanteDefaultDir
    var enchanteChats: [String: EnchanteChat] = [:]
    var enchanteRunning: () -> Bool = { NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == Monitor.enchanteBundleId } }
    private var tailRounds = 0

    var activeGate: Gate? { gates.first }

    var globalPhase: Phase {
        if !gates.isEmpty { return .arming }
        if control.active {
            if control.inflight == 0, let id = control.sessionId, sessions[id]?.phase == .waiting { return .waiting }
            return .control
        }
        // Chats with no activity for 30 min (e.g. an interrupted turn stuck on "thinking") don't decide the status; one waiting on you still does,
        // and so does one whose subagents / background commands are still running (those time out on their own, see checkLiveness).
        let recent = sessions.values.filter { s in
            let p = s.effectivePhase
            return p != .ended && (p == .waiting || p == .agents || Date().timeIntervalSince(max(s.lastEvent, s.narrationAt ?? .distantPast)) < 1800)
        }
        return recent.map(\.effectivePhase).max { $0.priority < $1.priority } ?? .idle
    }

    /// Total subagents and background commands still running, over all chats.
    var runningCounts: (agents: Int, tasks: Int) {
        sessions.values.filter { $0.phase != .ended }.reduce((0, 0)) { ($0.0 + $1.runningAgents.count, $0.1 + $1.runningTasks.count) }
    }

    /// The status line: "RUNNING · 2 AGENTS" while only background work is left, else the phase title.
    var globalTitle: String {
        let p = globalPhase
        guard p == .agents else { return p.title }
        let c = runningCounts
        return "RUNNING · " + waitingText(agents: c.agents, tasks: c.tasks).uppercased()
    }

    // MARK: ingest

    /// Background one-shot runs that chat apps start on their own (e.g. Brio's memory extraction) work in the
    /// system temp folder. They aren't the person's chats, so the HUD ignores them.
    static func isBackground(_ cwd: String) -> Bool {
        cwd.hasPrefix("/private/var/folders/") || cwd.hasPrefix("/var/folders/")
            || (cwd as NSString).lastPathComponent.lowercased().contains("oneshot")
    }

    func ingest(_ j: [String: Any], respond: @escaping (String) -> Void) {
        if Self.isBackground(j["cwd"] as? String ?? "") {
            if sessions.removeValue(forKey: j["session_id"] as? String ?? "") != nil { changed() }
            respond("")
            return
        }
        eventCount += 1
        let ev = j["hook_event_name"] as? String ?? "?"
        let sid = j["session_id"] as? String ?? "unknown"
        let s = sessions[sid] ?? { let n = Session(id: sid); sessions[sid] = n; return n }()
        if let cwd = j["cwd"] as? String, !cwd.isEmpty, s.cwd.isEmpty || ev == "SessionStart" { s.cwd = cwd }
        if let pm = j["permission_mode"] as? String { s.permissionMode = pm }
        if let ef = j["effort"] as? [String: Any], let lvl = ef["level"] { s.effort = "\(lvl)" }
        if (j["agent_id"] as? String ?? "").isEmpty, let tp = j["transcript_path"] as? String, !tp.isEmpty, tp != s.transcriptPath {
            s.transcriptPath = tp
            // Start at the end: only narration from now on, not the whole history.
            s.tailOffset = (try? FileManager.default.attributesOfItem(atPath: tp)[.size] as? UInt64) ?? 0
            s.tailBuffer = Data()
            let t = transcriptTitle(tp)
            if !t.isEmpty { s.chatTitle = t }
            if let u = transcriptLastUsage(tp) { s.tokens = u.tokens; s.tokensModel = u.model; s.tokensAt = Date() }
            let app = transcriptApp(tp)
            if !app.isEmpty { s.app = app }
        }
        s.lastEvent = Date()
        if s.phase == .ended && ev != "SessionEnd" { s.endedAt = nil; s.setPhase(.idle) }
        let agentId = (j["agent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var deferred = false

        switch ev {
        case "SessionStart":
            if s.phase == .ended || s.phase == .done { s.setPhase(.idle) }
            let src = j["source"] as? String ?? "start"
            // A fresh process for this chat (app restarted, or the chat reopened): whatever the old process was still
            // running in the background died with it. ("compact" and "clear" keep the same process.)
            if src == "startup" || src == "resume" {
                let n = s.endAll("chat restarted")
                if n > 0 { push(s, nil, "NOTE", "agent", "Chat restarted", "\(n) background job\(n == 1 ? "" : "s") from before the restart stopped") }
            }
            push(s, nil, "START", "session", "Session \(src)", s.cwd)

        case "SessionEnd":
            if control.sessionId == sid { endControl() }
            if chrome.sessionId == sid { chrome.inflight = 0 }
            s.inflight.removeAll()
            s.endAll("chat closed")
            s.setPhase(.ended)
            s.endedAt = Date()
            push(s, nil, "END", "session", "Session ended", j["reason"] as? String ?? "")

        case "UserPromptSubmit":
            if control.sessionId == sid { endControl() }
            if chrome.sessionId == sid { chrome.inflight = 0 }
            s.inflight.removeAll()
            let said = promptText(j["prompt"] as? String ?? "")
            s.lastPrompt = oneLine(said.isEmpty ? (j["prompt"] as? String ?? "") : said, 400)
            s.lastPromptAt = Date()
            if s.chatTitle.isEmpty && !said.isEmpty { s.chatTitle = oneLine(said, 80) }
            s.lastNarration = ""
            s.lastMessage = ""
            s.waitReason = ""
            s.setPhase(.thinking)
            let src = j["source"] as? String ?? "user"
            push(s, nil, "PROMPT", src, src == "user" ? "You" : src, s.lastPrompt)

        case "PreToolUse":
            deferred = pre(s, agentId, j, respond)

        case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
            post(s, agentId, j, failed: ev != "PostToolUse", denied: ev == "PermissionDenied")

        case "PermissionRequest":
            let tool = j["tool_name"] as? String ?? ""
            s.waitReason = "Approve \(Self.label(tool))"
            s.setPhase(.waiting)
            if ToolKind.classify(tool) == .takeover, control.active, control.sessionId == sid {
                control.inflight = max(0, control.inflight - 1)
            }
            speak("\(spoken(s.name)) needs your approval.", "needs")
            push(s, agentId, "ASK", "permission", "Permission needed", Self.label(tool) + " · " + Self.detail(tool, j["tool_input"] as? [String: Any] ?? [:]))
            sound("Ping")

        case "Notification":
            let type = j["notification_type"] as? String ?? ""
            let msg = oneLine(j["message"] as? String ?? "")
            if type == "permission_prompt" || type == "elicitation_dialog" || (type == "idle_prompt" && s.phase != .done) {
                if s.phase != .waiting { sound("Ping"); speak("\(spoken(s.name)) needs you.", "needs") }
                s.waitReason = msg
                s.setPhase(.waiting)
            }
            push(s, nil, "NOTE", type.isEmpty ? "note" : type, "Notification", msg)

        case "Stop":
            if control.sessionId == sid { endControl() }
            if chrome.sessionId == sid { chrome.inflight = 0 }
            s.inflight.removeAll()
            s.lastMessage = oneLine(j["last_assistant_message"] as? String ?? "", 280)
            s.waitReason = ""
            s.setPhase(.done)
            let finalText = clean(j["last_assistant_message"] as? String ?? "")
            // The final reply usually also arrives as narration; don't print it twice.
            push(s, nil, "DONE", "stop", "Turn complete", s.lastNarration.hasPrefix(String(finalText.prefix(60))) && !finalText.isEmpty ? "" : finalText, max: 700)
            if s.waitingOn.isEmpty {
                speak("\(spoken(s.name)) is done.", "done")
            } else {
                push(s, nil, "NOTE", "agent", "Reply finished, still running", s.waitingOn)
                speak("\(spoken(s.name)) replied. Still waiting on \(s.waitingOn).", "done")
            }
            if !s.lastMessage.isEmpty { speak(firstSentence(j["last_assistant_message"] as? String ?? s.lastMessage), "summary", .low) }
            sound("Glass")

        case "StopFailure":
            if control.sessionId == sid { endControl() }
            if chrome.sessionId == sid { chrome.inflight = 0 }
            s.inflight.removeAll()
            s.errorCount += 1
            let err = j["error"] as? String ?? (j["error_type"] as? String ?? "API error")
            s.lastMessage = oneLine(err)
            s.setPhase(.error)
            push(s, nil, "FAIL", "stop", "Turn failed", s.lastMessage)
            speak("\(spoken(s.name)) hit an error.", "errors")
            sound("Basso")

        case "SubagentStart":
            let id = agentId ?? UUID().uuidString
            let type = j["agent_type"] as? String ?? "agent"
            if let a = s.agents[id] {
                // Same agent again: resumed with SendMessage (or the launch reply got here first). One lane, not a second one.
                let was = a.ended != nil
                if let i = s.pendingAgentDescs.firstIndex(of: a.desc) { s.pendingAgentDescs.remove(at: i) }
                if a.type == "agent" || a.type.isEmpty { a.type = type }
                a.revive()
                push(s, a.type, "AGENT+", "agent", was ? "Subagent resumed" : "Subagent launched", a.desc)
            } else {
                let desc = s.pendingAgentDescs.isEmpty ? type : s.pendingAgentDescs.removeFirst()
                let a = agent(s, id, type: type)
                a.desc = desc
                push(s, type, "AGENT+", "agent", "Subagent launched", desc)
                speak("Launching \(spoken(type)) agent.", "agents", .low)
            }
            if let p = j["agent_transcript_path"] as? String, !p.isEmpty { s.agents[id]?.transcriptPath = p }

        case "SubagentStop":
            if let id = agentId, let a = s.agents[id] {
                if let p = j["agent_transcript_path"] as? String, !p.isEmpty { a.transcriptPath = p }
                if a.finish() {
                    push(s, a.type, "AGENT✓", "agent", "Subagent finished", a.desc)
                    speak("\(spoken(a.type)) agent finished.", "agents", .low)
                }
            } else {
                push(s, j["agent_type"] as? String, "AGENT✓", "agent", "Subagent finished", "")
            }

        case "PreCompact":
            s.setPhase(.compacting)
            push(s, nil, "COMPACT", "compact", "Compacting context", j["trigger"] as? String ?? "")

        case "PostCompact":
            s.recompute()
            if s.phase == .compacting { s.setPhase(.thinking) }
            push(s, nil, "COMPACT", "compact", "Context compacted", "")

        default:
            push(s, agentId.flatMap { s.agents[$0]?.type }, "EVENT", "other", ev, "")
        }

        if !deferred { respond("") }
        changed()
    }

    /// Returns true when the response is deferred (computer-control gate).
    private func pre(_ s: Session, _ agentId: String?, _ j: [String: Any], _ respond: @escaping (String) -> Void) -> Bool {
        let tool = j["tool_name"] as? String ?? "?"
        let input = j["tool_input"] as? [String: Any] ?? [:]
        let tuid = j["tool_use_id"] as? String ?? UUID().uuidString
        let hit = ToolKind.screen(tool, input: input, cwd: (j["cwd"] as? String) ?? (s.cwd.isEmpty ? nil : s.cwd))
        let (kind, note) = (hit.kind, hit.note)
        let label = Self.label(tool)
        let base = Self.detail(tool, input)
        let detail = note.isEmpty ? base : base.isEmpty ? note : "\(base) · \(note)"
        // A script that drives an app runs as long as the command may (its timeout, default 15 min); a single step, seconds.
        let limit: Double = hit.script ? min(max(((input["timeout"] as? NSNumber)?.doubleValue ?? 900_000) / 1000, 60), 7200) + 60 : 0
        s.toolCount += 1
        s.kindCounts[kind.rawValue, default: 0] += 1

        if let agentId {
            // A subagent's own tool. Unknown agents (started before the HUD, or their start event went missing) get a lane now.
            let a = agent(s, agentId, type: j["agent_type"] as? String)
            if let e = a.ended, Date().timeIntervalSince(e) > 2 {
                a.revive()
                push(s, a.type, "AGENT+", "agent", "Subagent working again", a.desc)
            }
            a.toolCount += 1; a.lastTool = label; a.lastDetail = detail
            a.lastEvent = Date(); a.inflight[tuid] = Date()
        } else {
            s.inflight[tuid] = Inflight(label: label, detail: detail, kind: kind, start: Date(), limit: limit)
            if kind == .agent { s.pendingAgentDescs.append(detail) }
            if tool == "SendMessage", let to = input["to"] as? String,
               let a = s.agents[to] ?? s.agents.values.first(where: { $0.desc == to }), a.ended != nil {
                a.revive()   // a finished agent picks up a new message and works again
                push(s, a.type, "AGENT+", "agent", "Subagent resumed", a.desc)
            }
            if tool == "TaskStop" || tool == "KillShell" || tool == "KillBash",
               let id = (input["task_id"] as? String) ?? (input["shell_id"] as? String) ?? (input["id"] as? String) {
                if let a = s.agents[id], a.finish("stopped") { push(s, a.type, "AGENT✓", "agent", "Subagent stopped", a.desc) }
                if let t = s.tasks[id], t.finish("stopped") { push(s, nil, "TASK✓", "shell", "Background command stopped", t.label) }
            }
            s.recompute()
        }
        // Subagents that drive the screen still own the screen.
        if agentId != nil, kind == .takeover || kind == .appControl || kind == .chrome || kind == .ask || kind == .access {
            s.inflight[tuid] = Inflight(label: label, detail: detail, kind: kind, start: Date(), limit: limit)
            s.recompute()
        }
        if kind == .access || kind == .ask { sound("Ping") }
        if kind == .access { speak("I need access to your screen.", "needs") }
        if kind == .ask { speak("\(spoken(s.name)) has a question for you.", "needs") }
        push(s, agentId.flatMap { s.agents[$0]?.type }, "TOOL", kind.rawValue, label, detail, agentId: agentId)

        if tool.hasPrefix(ToolKind.chromePrefix) { lastHookChrome = Date() }
        if kind == .takeover { return gateOrProceed(s, tuid: tuid, label: label, detail: detail, respond: respond) }
        if kind == .chrome { return chromeAction(s, label, detail, respond: respond) }
        if kind == .appControl { return appAction(s, app: hit.app, label, detail.isEmpty ? label : detail, limit: max(90, limit), respond: respond) }
        return false
    }

    private func post(_ s: Session, _ agentId: String?, _ j: [String: Any], failed: Bool, denied: Bool) {
        let tool = j["tool_name"] as? String ?? "?"
        let tuid = j["tool_use_id"] as? String
        // The kind it had when it started (safari-control's steps file may have changed since).
        let kind = tuid.flatMap { s.inflight[$0]?.kind } ?? ToolKind.classify(tool, input: j["tool_input"] as? [String: Any] ?? [:]).kind
        if failed { s.errorCount += 1 }
        if let agentId, let a = s.agents[agentId] {
            if let tuid { a.inflight.removeValue(forKey: tuid) }
            a.lastEvent = Date()
        }
        if let tuid { s.inflight.removeValue(forKey: tuid) }
        else if let k = s.inflight.first(where: { $0.value.label == Self.label(tool) })?.key { s.inflight.removeValue(forKey: k) }
        let input = j["tool_input"] as? [String: Any] ?? [:]
        let resp = j["tool_response"] as? [String: Any] ?? [:]
        if agentId == nil, kind == .agent {
            let desc = Self.detail(tool, input)
            let rid = (resp["agentId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if resp["status"] as? String == "async_launched" || resp["isAsync"] as? Bool == true {
                // Background agent: the tool returns right away but the agent keeps working until its task notice
                // (or SubagentStop) arrives. Not finished yet.
                if let rid {
                    let known = s.agents[rid] != nil
                    let a = agent(s, rid, type: (input["subagent_type"] as? String) ?? "general-purpose")
                    a.background = true
                    if !known || a.desc == a.type || a.desc.isEmpty {
                        a.desc = (resp["description"] as? String).map { oneLine($0) } ?? desc
                        if let i = s.pendingAgentDescs.firstIndex(of: desc) { s.pendingAgentDescs.remove(at: i) }
                    }
                }
            } else {
                // Foreground agent: the tool returns when the agent is done.
                let a = rid.flatMap { s.agents[$0] } ?? s.agents.values.first(where: { $0.ended == nil && $0.desc == desc })
                if let a, a.finish(failed ? "failed" : "") { push(s, a.type, "AGENT✓", "agent", "Subagent finished", a.desc) }
            }
        }
        if agentId == nil, let bid = resp["backgroundTaskId"] as? String, !bid.isEmpty, s.tasks[bid] == nil {
            // Background command: runs until its task notice; give up after its own time limit (default 30 min, max 2 h).
            let ms = (input["timeout"] as? NSNumber)?.doubleValue ?? 1_800_000
            let t = BgTask(id: bid, label: Self.detail(tool, input), limit: min(max(ms / 1000, 60), 7200) + 120)
            s.tasks[bid] = t
            s.taskOrder.append(bid)
            if s.taskOrder.count > 40, let old = s.taskOrder.first(where: { s.tasks[$0]?.ended != nil }) {
                s.taskOrder.removeAll { $0 == old }; s.tasks.removeValue(forKey: old)
            }
            push(s, nil, "TASK+", "shell", "Background command started", t.label)
        }
        if kind == .takeover || kind == .appControl {
            control.inflight = max(0, control.inflight - 1)
            control.lastActivity = Date()
            control.lastPost = Date()
        }
        if kind == .release, control.active { endControl() }
        if kind == .chrome { chromeActionDone() }
        if kind == .appControl { appActionDone() }
        if s.phase == .waiting || s.phase == .arming || !s.inflight.isEmpty || [.working, .observing, .browsing, .chrome, .operating, .control].contains(s.phase) {
            s.waitReason = ""
            if s.phase == .waiting && s.inflight.isEmpty { s.setPhase(.thinking) }
            s.recompute()
        }
        if failed || denied {
            push(s, agentId.flatMap { s.agents[$0]?.type }, denied ? "DENIED" : "FAIL", kind.rawValue, Self.label(tool),
                 oneLine(j["error"] as? String ?? (j["reason"] as? String ?? "")), agentId: agentId)
        }
    }

    // MARK: subagents and background commands

    /// The chat's record for a subagent, created on first sight (one per agent id, however often it starts).
    func agent(_ s: Session, _ id: String, type: String?) -> AgentInfo {
        if let a = s.agents[id] {
            if let type, !type.isEmpty, a.type == "agent" { a.type = type; if a.desc == "agent" { a.desc = type } }
            return a
        }
        let t = (type?.isEmpty == false ? type : nil) ?? "agent"
        let a = AgentInfo(id: id, type: t, desc: t)
        a.transcriptPath = s.subagentTranscript(id)
        s.agents[id] = a
        s.agentOrder.append(id)
        // Keep the list short: forget the oldest finished agents.
        while s.agentOrder.count > 40, let old = s.agentOrder.first(where: { s.agents[$0]?.ended != nil }) {
            s.agentOrder.removeAll { $0 == old }; s.agents.removeValue(forKey: old)
        }
        return a
    }

    /// A "<task-notification>" the chat app writes into the transcript when a background agent or command stops
    /// (status completed / failed / killed / stopped). Works for agents whose SubagentStop never arrives.
    func taskNotice(_ s: Session, _ text: String) -> Bool {
        func all(_ pattern: String) -> [String] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = text as NSString
            return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
        }
        let status = all("<status>([^<]+)</status>").first?.trimmingCharacters(in: .whitespaces) ?? "completed"
        guard ["completed", "failed", "killed", "stopped", "error", "cancelled", "canceled", "timeout", "timed_out"].contains(status) else { return false }
        let reason = status == "completed" ? "" : status
        var hit = false
        for id in all("<task-id>([^<]+)</task-id>") {
            if let a = s.agents[id], a.finish(reason) {
                push(s, a.type, "AGENT✓", "agent", reason.isEmpty ? "Subagent finished" : "Subagent \(status)", a.desc)
                hit = true
            } else if let t = s.tasks[id], t.finish(reason) {
                push(s, nil, "TASK✓", "shell", reason.isEmpty ? "Background command finished" : "Background command \(status)", t.label)
                hit = true
            }
        }
        return hit
    }

    /// Subagents and background commands that never report back (chat killed, app restarted, events lost) must not stay
    /// "running" forever. A subagent counts as gone after 10 min with no hook event and no write to its own transcript
    /// (20 min while one of its tools is still running); a background command after its own time limit.
    @discardableResult func checkLiveness(_ s: Session, now: Date = Date()) -> Bool {
        var dirty = false
        for a in s.runningAgents {
            var seen = a.lastEvent
            if !a.transcriptPath.isEmpty, let m = (try? FileManager.default.attributesOfItem(atPath: a.transcriptPath))?[.modificationDate] as? Date, m > seen { seen = m }
            let quiet = now.timeIntervalSince(seen)
            if quiet > (a.inflight.isEmpty ? 600 : 1200), a.finish("lost", at: now) {
                push(s, a.type, "AGENT✓", "agent", "Subagent stopped reporting", "no activity for \(Int(quiet / 60)) min, no longer counted as running")
                dirty = true
            }
        }
        for t in s.runningTasks where now.timeIntervalSince(t.started) > t.limit {
            t.finish("timeout", at: now)
            push(s, nil, "TASK✓", "shell", "Background command no longer counted", "\(t.label) (past its \(Int((t.limit - 120) / 60)) min limit)")
            dirty = true
        }
        return dirty
    }

    // MARK: computer-control gate

    private func gateOrProceed(_ s: Session, tuid: String, label: String, detail: String, respond: @escaping (String) -> Void) -> Bool {
        let now = Date()
        guard settings.gateEnabled else { beginControl(s, label, detail); return false }
        let inSession = control.active && now.timeIntervalSince(control.lastActivity) < settings.holdSeconds
        let idle = secondsSinceUserInput()
        // Any input after Claude's last action finished came from the person, not Claude.
        let touched = idle + 0.35 < now.timeIntervalSince(control.lastPost)
        if inSession && !(touched && idle < 4) {
            beginControl(s, label, detail)
            return false
        }
        gateSeq += 1
        let g = Gate(id: gateSeq, sessionId: s.id, toolUseId: tuid, label: label, detail: detail,
                     full: inSession ? 1.5 : max(1, settings.countdown), respond: respond)
        gates.append(g)
        s.setPhase(.arming)
        sound("Funk")
        speak(inSession ? "Taking the screen again." : "Hands off. I'm taking the screen in \(Int(max(1, settings.countdown))).", "screen", .urgent)
        push(s, nil, "ARMING", "takeover", "Requesting your screen", detail.isEmpty ? label : detail)
        return true
    }

    /// A screen action reported back (finished).
    func screenActionDone() {
        control.inflight = max(0, control.inflight - 1)
        control.lastActivity = Date()
        control.lastPost = Date()
    }

    func beginControl(_ s: Session, _ label: String, _ detail: String) {
        if !control.active {
            control.active = true
            control.since = Date()
            push(s, nil, "CONTROL", "takeover", "Claude has the screen", detail.isEmpty ? label : detail)
        }
        control.sessionId = s.id
        control.lastActivity = Date()
        control.inflight += 1
        control.label = label
        control.detail = detail
        s.recompute()
    }

    func endControl(note: String = "") {
        guard control.active else { return }
        let sid = control.sessionId
        control.active = false
        control.inflight = 0
        control.returnedAt = Date()
        if let sid, let s = sessions[sid] {
            s.inflight = s.inflight.filter { $0.value.kind != .takeover }
            s.recompute()
            push(s, nil, "RELEASED", "release", "Screen returned to you", note)
        }
        sound("Pop")
        speak("Screen is yours.", "screen", .urgent)
        changed()
    }

    func resolveGate(proceed: Bool, reason: String = "") {
        guard let g = gates.first else { return }
        gates.removeFirst()
        guard let s = sessions[g.sessionId] else { g.respond?(""); return }
        if proceed {
            beginControl(s, g.label, g.detail)
            g.respond?("")
        } else {
            s.inflight.removeValue(forKey: g.toolUseId)
            if s.phase == .arming { s.setPhase(.thinking) }
            s.recompute()
            let why = reason.isEmpty
                ? "AgentHUD: the user blocked this computer-control action because they are using the computer. Do not retry it right away; tell them what you were about to do and wait for their go-ahead."
                : reason
            let out: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": why]]
            let data = (try? JSONSerialization.data(withJSONObject: out)) ?? Data()
            g.respond?(String(data: data, encoding: .utf8) ?? "")
            push(s, nil, "BLOCKED", "takeover", "Screen control blocked", reason.isEmpty ? "by you" : "you kept working")
            speak("Understood. Standing down.", "screen", .urgent)
            sound("Basso")
        }
        changed()
    }

    // MARK: tick

    private func tick() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        var dirty = false
        if let g = gates.first {
            let idle = secondsSinceUserInput()
            g.userBusy = idle < 0.8
            if g.userBusy && !g.spokeBusy && now.timeIntervalSince(g.started) > 0.8 { g.spokeBusy = true; speak("You're using the mouse. I'll wait.", "screen", .urgent) }
            g.remaining = g.userBusy ? g.full : g.remaining - dt
            dirty = true
            if g.remaining <= 0 {
                resolveGate(proceed: true)
            } else if now.timeIntervalSince(g.started) > 30 {
                resolveGate(proceed: false, reason: "AgentHUD: the user kept using the mouse/keyboard for 30 seconds, so this computer-control action was held back. Wait for them or ask before trying again.")
            }
        }
        if control.active {
            let quiet = now.timeIntervalSince(control.lastActivity)
            let silent = control.sessionId.flatMap { sessions[$0] }.map { now.timeIntervalSince($0.lastEvent) } ?? quiet
            if control.inflight == 0 && quiet > settings.holdSeconds {
                endControl()
            } else if control.inflight > 0 && silent > 60 {
                endControl(note: "Screen action never reported back (interrupted?) — released")
            } else if quiet > 180 {
                endControl(note: "No screen activity for 3 min — released")
            }
            dirty = true
        }
        if chromeTick(now) { dirty = true }
        if appUseTick(now) { dirty = true }
        if chrome.active || chrome.returnedAt.map({ now.timeIntervalSince($0) < 3 }) == true { dirty = true }
        for (id, s) in sessions {
            if let e = s.endedAt, now.timeIntervalSince(e) > 90 { sessions.removeValue(forKey: id); dirty = true; continue }
            // Sessions that vanished without a SessionEnd (app quit, crash) age out after 3 h of silence.
            if now.timeIntervalSince(s.lastEvent) > 3 * 3600 { sessions.removeValue(forKey: id); dirty = true; continue }
            // Drop tools that never reported back (interrupted turns). Screen tools finish in seconds,
            // so give up on them once the session has been silent for 90 s; other tools (long builds) get 15 min.
            let silent = now.timeIntervalSince(s.lastEvent)
            let stale = s.inflight.filter {
                $0.value.limit > 0 ? silent > $0.value.limit
                    : [.takeover, .appControl, .observe, .browser, .chrome].contains($0.value.kind) ? silent > 90 : now.timeIntervalSince($0.value.start) > 900
            }
            if !stale.isEmpty { stale.keys.forEach { s.inflight.removeValue(forKey: $0) }; s.recompute(); dirty = true }
        }
        if now.timeIntervalSince(lastLiveness) > 5 {
            lastLiveness = now
            for s in sessions.values where checkLiveness(s, now: now) { dirty = true }
        }
        if dirty { changed() }
    }

    // MARK: helpers

    private func changed() {
        sessions.values.forEach { $0.syncShown() }
        guard !changePending else { return }
        changePending = true
        DispatchQueue.main.async { [weak self] in
            self?.changePending = false
            self?.onChange?()
        }
    }

    func notifyChanged() { changed() }
    func onSpeakDone(_ s: Session) { speak("\(spoken(s.name)) is done.", "done") }
    func pushItem(_ item: FeedItem) {
        feed.append(item)
        if feed.count > 400 { feed.removeFirst(feed.count - 400) }
        onFeed?(item)
    }

    /// Collects feed lines instead of sending them (used while catching up on an Enchanté chat's history).
    var replay: [FeedItem]?

    func push(_ s: Session, _ agent: String?, _ ev: String, _ kind: String, _ label: String, _ detail: String, agentId: String? = nil, max: Int = 110, at: Date? = nil) {
        let item = FeedItem(t: at ?? Date(), sid: s.id, session: s.name, agent: agent, agentId: agentId, ev: ev, kind: kind, label: label, detail: oneLine(detail, max))
        if replay != nil { replay!.append(item); return }
        feed.append(item)
        if feed.count > 400 { feed.removeFirst(feed.count - 400) }
        onFeed?(item)
    }

    private var lastSound: [String: Date] = [:]
    func sound(_ name: String) {
        guard settings.sounds, !muted else { return }
        if let t = lastSound[name], Date().timeIntervalSince(t) < 1.2 { return }
        lastSound[name] = Date()
        NSSound(named: NSSound.Name(name))?.play()
    }

    static func label(_ tool: String) -> String {
        if tool.hasPrefix("mcp__") {
            let parts = tool.dropFirst(5).components(separatedBy: "__")
            var server = parts.first ?? ""
            if server == "computer-use" { server = "computer" }
            else if server == "claude-in-chrome" { server = "chrome" }
            else if server == "Claude_Browser" { server = "browser" }
            else if server.count > 18 { server = String(server.prefix(6)) }
            return parts.count > 1 ? "\(server)·\(parts.dropFirst().joined(separator: "_"))" : server
        }
        return tool
    }

    static func detail(_ tool: String, _ i: [String: Any]) -> String {
        func str(_ k: String) -> String? { (i[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func base(_ p: String) -> String { (p as NSString).lastPathComponent }
        switch tool {
        case "Bash", "PowerShell": return str("description").map { oneLine($0) } ?? "$ " + oneLine(str("command") ?? "")
        case "Edit", "Write", "MultiEdit", "Read": return base(str("file_path") ?? "")
        case "NotebookEdit": return base(str("notebook_path") ?? "")
        case "Grep", "Glob": return oneLine(str("pattern") ?? "")
        case "ToolSearch": return oneLine(str("query") ?? "")
        case "WebFetch": return URL(string: str("url") ?? "")?.host ?? ""
        case "WebSearch": return oneLine(str("query") ?? "")
        case "Agent", "Task": return oneLine(str("description") ?? str("subagent_type") ?? "")
        case "Skill": return str("skill") ?? ""
        case "AskUserQuestion":
            if let qs = i["questions"] as? [[String: Any]], let q = qs.first?["question"] as? String { return oneLine(q) }
            return "Question for you"
        case "ExitPlanMode": return "Plan ready for review"
        default: break
        }
        if tool.hasPrefix(ToolKind.cu) {
            let action = String(tool.dropFirst(ToolKind.cu.count))
            if let acts = i["actions"] as? [[String: Any]] {
                let names = acts.compactMap { ($0["action"] as? String) ?? ($0["name"] as? String) }
                return "\(acts.count) actions: " + oneLine(names.prefix(5).joined(separator: ", "), 70)
            }
            var bits: [String] = []
            for k in ["app", "app_name", "application", "name", "bundle_id"] { if let v = str(k) { bits.append(v); break } }
            if let apps = i["apps"] as? [Any] { bits.append(apps.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["name"] as? String) }.joined(separator: ", ")) }
            if let t = str("text") { bits.append("“\(oneLine(t, 40))”") }
            if let k = str("key") ?? str("keys") { bits.append(k) }
            if let c = i["coordinate"] as? [Any], c.count == 2 { bits.append("@\(c[0]),\(c[1])") }
            return bits.isEmpty ? action : oneLine(bits.joined(separator: " "))
        }
        if tool.hasPrefix(ToolKind.chromePrefix) {
            if let v = str("action_summary") { return oneLine(v) }
            if let acts = i["actions"] as? [[String: Any]] {
                let sums = acts.compactMap { ($0["input"] as? [String: Any])?["action_summary"] as? String }
                return "\(acts.count) steps" + (sums.isEmpty ? "" : ": " + oneLine(sums.prefix(3).joined(separator: "; "), 80))
            }
        }
        for k in ["url", "action", "query", "text", "name", "path", "title"] { if let v = str(k) { return oneLine(v) } }
        return ""
    }

    // MARK: narration (transcript tail)

    /// Reads whatever the session appended to its transcript since last time and posts Claude's chat text.
    func tailTranscripts() {
        var dirty = false
        for s in sessions.values where !s.transcriptPath.isEmpty && s.phase != .ended {
            guard let fh = FileHandle(forReadingAtPath: s.transcriptPath) else { continue }
            defer { try? fh.close() }
            let size = (try? fh.seekToEnd()) ?? 0
            if size < s.tailOffset { s.tailOffset = size; s.tailBuffer = Data(); continue }   // rewritten
            if size == s.tailOffset { continue }
            try? fh.seek(toOffset: s.tailOffset)
            let chunk = (try? fh.read(upToCount: Int(min(size - s.tailOffset, 8 << 20)))) ?? Data()
            s.tailOffset += UInt64(chunk.count)
            s.tailBuffer.append(chunk)
            while let nl = s.tailBuffer.firstIndex(of: 0x0A) {
                let line = s.tailBuffer.subdata(in: s.tailBuffer.startIndex..<nl)
                s.tailBuffer.removeSubrange(s.tailBuffer.startIndex...nl)
                // The chat was renamed: pick up the new title.
                if line.range(of: Data("\"customTitle\":\"".utf8)) != nil,
                   let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   let t = d["customTitle"] as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty {
                    s.chatTitle = oneLine(t, 80); dirty = true; continue
                }
                // A background agent or command stopped: the chat app notes it in the transcript.
                if line.range(of: Data("<task-notification>".utf8)) != nil, line.count < 8 << 20,
                   let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    let text = (d["content"] as? String) ?? ((d["message"] as? [String: Any])?["content"] as? String) ?? ""
                    if text.hasPrefix("<task-notification>"), taskNotice(s, text) { dirty = true }
                    continue
                }
                guard line.count < 4 << 20, line.range(of: Data("\"type\":\"assistant\"".utf8)) != nil,
                      let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      d["isSidechain"] as? Bool != true else { continue }
                if let u = usageTokens(d) { s.tokens = u.tokens; s.tokensModel = u.model; s.tokensAt = Date(); dirty = true }
                guard let blocks = (d["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
                for b in blocks where b["type"] as? String == "text" {
                    let text = clean(b["text"] as? String ?? "")
                    guard !text.isEmpty else { continue }
                    if !s.lastMessage.isEmpty, text.hasPrefix(String(s.lastMessage.prefix(60))), s.phase == .done { continue }
                    s.lastNarration = oneLine(text, 400)
                    s.narrationAt = Date()
                    push(s, nil, "SAY", "narration", "Claude", text, max: 700)
                    dirty = true
                }
            }
            if s.tailBuffer.count > 16 << 20 { s.tailBuffer = Data() }
        }
        if dirty { changed() }
    }

    // MARK: usage (pushed by the agent-hud-usage mod)

    private(set) var limits: [[String: Any]] = []
    private(set) var limitsAt: Date?

    func ingestUsage(_ j: [String: Any]) {
        if Self.isBackground(j["cwd"] as? String ?? "") { return }
        let sid = j["session_id"] as? String ?? "unknown"
        let s = sessions[sid] ?? { let n = Session(id: sid); sessions[sid] = n; return n }()
        if s.cwd.isEmpty, let cwd = j["cwd"] as? String { s.cwd = cwd }
        var u: [String: Any] = [:]
        for k in ["model", "context", "costUsd", "cache"] { if let v = j[k], !(v is NSNull) { u[k] = v } }
        s.usage = u
        s.usageAt = Date()
        if let l = j["limits"] as? [[String: Any]], !l.isEmpty { limits = l; limitsAt = Date() }
        changed()
    }

    // MARK: snapshot

    func snapshot() -> [String: Any] {
        let now = Date()
        var sess: [[String: Any]] = []
        for s in sessions.values.sorted(by: { $0.started < $1.started }) {
            let top = s.topInflight
            s.syncShown()
            let eff = s.effectivePhase
            let tasks: [[String: Any]] = s.taskOrder.compactMap { s.tasks[$0] }.suffix(12).map { t in
                ["id": t.id, "label": t.label, "started": ms(t.started), "ended": t.ended.map(ms) ?? 0, "endReason": t.endReason]
            }
            // Every running agent, plus the latest finished ones (one entry per agent id).
            let list = s.agentOrder.compactMap { s.agents[$0] }
            let keep = list.enumerated().filter { $0.element.ended == nil || $0.offset >= list.count - 12 }.map(\.element)
            let agents: [[String: Any]] = keep.map { a in
                ["id": a.id, "type": a.type, "desc": a.desc, "started": ms(a.started), "ended": a.ended.map(ms) ?? 0,
                 "tools": a.toolCount, "last": a.lastTool, "lastDetail": a.lastDetail, "endReason": a.endReason,
                 "background": a.background, "lastEvent": ms(a.lastEvent)]
            }
            let history: [[String: Any]] = s.history.suffix(120).map { ["t": ms($0.0), "p": $0.1.rawValue] }
            var o: [String: Any] = [
                "id": s.id, "name": s.name, "chatTitle": s.chatTitle, "cwd": s.cwd, "phase": eff.rawValue, "title": eff.title,
                "phaseSince": ms(s.phaseSince), "started": ms(s.started), "lastEvent": ms(s.lastEvent),
                "tool": top?.label ?? "", "detail": top?.detail ?? "", "kind": top?.kind.rawValue ?? "",
                "inflight": s.inflight.count, "toolCount": s.toolCount, "errorCount": s.errorCount,
            ]
            o.merge([
                "lastPrompt": s.lastPrompt, "lastMessage": s.lastMessage, "waitReason": s.waitReason,
                "mode": s.permissionMode, "kinds": s.kindCounts, "effort": s.effort,
                "transcript": (s.transcriptPath as NSString).lastPathComponent, "lastPromptAt": s.lastPromptAt.map(ms) ?? 0,
                "narration": s.lastNarration, "narrationAt": s.narrationAt.map(ms) ?? 0,
                "usage": s.usage, "usageAt": s.usageAt.map(ms) ?? 0,
            ] as [String: Any]) { $1 }
            o.merge([
                "basePhase": s.phase.rawValue, "waitingOn": s.waitingOn, "app": s.app,
                "runningAgents": s.runningAgents.count, "runningTasks": s.runningTasks.count,
                "history": history, "agents": agents, "tasks": tasks,
            ] as [String: Any]) { $1 }
            sess.append(o)
            sess[sess.count - 1]["tokens"] = s.tokens
            sess[sess.count - 1]["tokensModel"] = s.tokensModel
            sess[sess.count - 1]["tokensAt"] = s.tokensAt.map(ms) ?? 0
        }
        var gate: Any = NSNull()
        if let g = gates.first {
            gate = ["id": g.id, "session": sessions[g.sessionId]?.name ?? "", "label": g.label, "detail": g.detail,
                    "remaining": g.remaining, "full": g.full, "userBusy": g.userBusy, "waited": now.timeIntervalSince(g.started), "queued": gates.count - 1]
        }
        let gp = globalPhase
        let rc = runningCounts
        return [
            "now": ms(now), "phase": gp.rawValue, "title": globalTitle, "events": eventCount,
            "runningAgents": rc.agents, "runningTasks": rc.tasks,
            "control": ["active": control.active, "executing": control.inflight > 0, "since": control.since.map(ms) ?? 0,
                        "lastActivity": ms(control.lastActivity), "label": control.label, "detail": control.detail,
                        "session": control.sessionId.flatMap { sessions[$0]?.name } ?? "",
                        "returnedAt": control.returnedAt.map(ms) ?? 0, "hold": settings.holdSeconds],
            "gate": gate,
            "chrome": chromeSnapshot,
            "app": appSnapshot,
            "limits": limits, "limitsAt": limitsAt.map(ms) ?? 0,
            "settings": ["gate": settings.gateEnabled, "countdown": settings.countdown, "sounds": settings.sounds,
                         "overlay": settings.overlay, "toasts": settings.toasts, "pinned": settings.pinned,
                         "chromeWatch": settings.chromeWatch, "chromeLead": settings.chromeLead,
                         "appWarn": settings.appWarn, "appLead": settings.appLead],
            "sessions": sess,
        ]
    }

    func feedJSON(limit: Int = 200) -> [[String: Any]] { feed.suffix(limit).map(\.json) }
}

import Foundation

/// Claude working in one of the person's apps (Safari, Finder, …) without moving the mouse: Brio's safari-control
/// `js` / `press` steps, AppleScript `tell application "…"` (inline or from a .applescript file), and scripts that do
/// those things from inside (Camden's Web Modeler push, `push_wm.py`, opens its own Safari window and runs steps in it).
/// No countdown (the mouse is never moved), but a heads-up: a cyan screen edge, a CLAUDE IS USING SAFARI pill, a spoken
/// warning, and SAFARI IS YOURS when it lets go. The first action of a stint waits a moment (settings.appLead) so a
/// window that pops up doesn't catch the person mid-typing.
struct AppUseState {
    var active = false
    /// The app in use ("Safari"), "" when the script doesn't say.
    var app = ""
    var sessionId: String?
    var since: Date?
    var lastActivity = Date.distantPast
    var inflight = 0
    var label = ""
    var detail = ""
    /// Heads-up shown until this time before the first action of a stint runs.
    var armingUntil: Date?
    var returnedAt: Date?
    var returnedApp = ""
    /// How long the running actions may stay silent before they count as lost (scripts run for minutes).
    var limit: Double = 90
}

/// What a shell command does to the screen or an app, when anything.
struct ScreenHit {
    var kind: ToolKind
    var note: String
    /// The app it works in ("Safari"), "" when unknown.
    var app = ""
    /// A script file that drives an app from inside (one command, runs as long as the script does).
    var script = false

    var rank: Int { kind == .takeover ? 3 : kind == .appControl ? 2 : kind == .observe ? 1 : 0 }
}

/// Reads shell commands the way the shell would (roughly): which programs run, and what script files they run.
enum ScreenScan {
    /// The command split into simple commands (at ; & | && || newlines and parentheses, outside quotes), each a list of
    /// words with the quotes taken off.
    static func segments(_ c: String) -> [[String]] {
        let c = withoutHeredocs(c)
        var segs: [[String]] = [], cur: [String] = []
        var tok = "", inTok = false, esc = false
        var q: Character?
        func endTok() { if inTok { cur.append(tok); tok = ""; inTok = false } }
        func endSeg() { endTok(); if !cur.isEmpty { segs.append(cur); cur = [] } }
        for ch in c {
            if esc { tok.append(ch); inTok = true; esc = false; continue }
            if let qq = q {
                if ch == qq { q = nil } else if ch == "\\" && qq == "\"" { esc = true } else { tok.append(ch) }
                continue
            }
            switch ch {
            case "\\": esc = true; inTok = true
            case "\"", "'": q = ch; inTok = true
            case " ", "\t": endTok()
            case ";", "&", "|", "\n", "(", ")", "`": endSeg()
            default: tok.append(ch); inTok = true
            }
        }
        endSeg()
        return segs
    }

    /// The command without the text of its here-documents (`cat > x.js <<'EOF' … EOF`, `python3 - <<EOF …`): that text
    /// is data or code for another program, not commands the shell runs.
    static func withoutHeredocs(_ c: String) -> String {
        guard c.contains("<<") else { return c }
        let re = try! NSRegularExpression(pattern: #"<<-?\s*(?:'([^']+)'|"([^"]+)"|\\?([A-Za-z_][A-Za-z0-9_]*))"#)
        var out: [Substring] = [], ends: [String] = []
        for line in c.split(separator: "\n", omittingEmptySubsequences: false) {
            if let end = ends.first {
                if line.trimmingCharacters(in: .whitespaces) == end { ends.removeFirst() }
                continue
            }
            out.append(line)
            let l = String(line)
            for m in re.matches(in: l, range: NSRange(l.startIndex..., in: l)) {
                // Not a here-string (<<<).
                if let r = Range(m.range, in: l), r.lowerBound > l.startIndex, l[l.index(before: r.lowerBound)] == "<" { continue }
                for g in 1...3 { if let r = Range(m.range(at: g), in: l) { ends.append(String(l[r])); break } }
            }
        }
        return out.joined(separator: "\n")
    }

    /// $NAME and ${NAME} filled in from the folder (PWD), the home folder and NAME=value words seen earlier.
    static func expand(_ w: String, _ vars: [String: String]) -> String {
        guard w.contains("$") else { return w }
        let re = try! NSRegularExpression(pattern: #"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?"#)
        var out = w
        for m in re.matches(in: w, range: NSRange(w.startIndex..., in: w)).reversed() {
            guard let r = Range(m.range, in: out), let n = Range(m.range(at: 1), in: w), let v = vars[String(w[n])] else { continue }
            out.replaceSubrange(r, with: v)
        }
        return out
    }

    static let wrappers: Set<String> = ["env", "exec", "nohup", "time", "command", "caffeinate", "sudo", "nice", "builtin"]
    static let scriptExts: Set<String> = ["py", "sh", "bash", "zsh", "command", "js", "mjs", "cjs", "rb", "pl", "applescript", "scpt", "swift"]

    static func isInterpreter(_ base: String) -> Bool {
        base.range(of: #"^(python[0-9.]*|bash|sh|zsh|node|ruby|perl|osascript|swift)$"#, options: .regularExpression) != nil
    }

    /// A segment without leading VAR=value words and wrappers (env, caffeinate -i, …).
    static func strip(_ seg: [String]) -> [String] {
        var t = seg[...]
        while let f = t.first {
            if f.contains("="), !f.hasPrefix("/"), !f.hasPrefix("-"), !f.hasPrefix(".") { t = t.dropFirst(); continue }
            if wrappers.contains((f as NSString).lastPathComponent) {
                t = t.dropFirst()
                while let g = t.first, g.hasPrefix("-") { t = t.dropFirst() }
                continue
            }
            break
        }
        return Array(t)
    }

    static func base(_ word: String) -> String { (word as NSString).lastPathComponent }

    static func resolve(_ p: String, _ dir: String?) -> String? {
        var p = p
        if p.hasPrefix("~") { p = NSHomeDirectory() + p.dropFirst() }
        if !p.hasPrefix("/") {
            guard let dir, !dir.isEmpty else { return nil }
            p = (dir as NSString).appendingPathComponent(p)
        }
        return (p as NSString).standardizingPath
    }

    static func text(_ path: String, max: Int = 1_000_000) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              (a[.type] as? FileAttributeType) == .typeRegular,
              let size = a[.size] as? Int, size <= max,
              let d = FileManager.default.contents(atPath: path) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    /// The apps an AppleScript names: tell application "Safari", application "Finder" … (not System Events).
    static func apps(in text: String) -> [String] {
        var out: [String] = []
        let re = try! NSRegularExpression(pattern: #"\bapp(?:lication)?\s+"([^"]{1,60})""#)
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let a = String(text[r])
            if a != "System Events", !out.contains(a) { out.append(a) }
        }
        return out
    }

    static func has(_ text: String, _ re: String) -> Bool { text.range(of: re, options: .regularExpression) != nil }

    static func keysOrClicks(_ text: String) -> Bool {
        text.contains("System Events") && has(text, #"keystroke|key code|key down|\bclick\b"#)
    }

    /// AppleScript source (inline -e lines or a .applescript file).
    static func appleScript(_ text: String) -> ScreenHit? {
        if keysOrClicks(text) { return ScreenHit(kind: .takeover, note: "AppleScript: keys/clicks") }
        let a = apps(in: text)
        if let first = a.first { return ScreenHit(kind: .appControl, note: "AppleScript: " + a.prefix(3).joined(separator: ", "), app: first) }
        if text.contains("tell app") { return ScreenHit(kind: .appControl, note: "AppleScript") }
        return nil
    }

    /// A script file that's about to run: does it drive the screen or an app from inside?
    static func scriptFile(_ path: String) -> ScreenHit? {
        let name = base(path)
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "scpt" { return ScreenHit(kind: .appControl, note: "AppleScript: " + name, script: true) }   // compiled, can't read it
        guard let t = text(path) else { return nil }
        if ext == "applescript" {
            guard var h = appleScript(t) else { return nil }
            h.note += " (\(name))"; h.script = true
            return h
        }
        if has(t, #"\bcliclick\b"#) || keysOrClicks(t) { return ScreenHit(kind: .takeover, note: "\(name): mouse/keys", script: true) }
        if Fusion.drives(t) { return ScreenHit(kind: .appControl, note: "\(name) drives Fusion", app: Fusion.app, script: true) }
        var found: [String] = []
        var touches = false
        if t.contains("safari-control") { found.append("Safari") }
        if t.contains("osascript") {
            for a in apps(in: t) where !found.contains(a) { found.append(a) }
            // AppleScript files it runs (named in the script, next to it or in a folder below it).
            let dir = (path as NSString).deletingLastPathComponent
            let re = try! NSRegularExpression(pattern: #"[A-Za-z0-9_~./+\-]*?([A-Za-z0-9_\-]+\.applescript)"#)
            var seen = Set<String>()
            for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)).prefix(40) {
                guard let r = Range(m.range(at: 0), in: t), let r1 = Range(m.range(at: 1), in: t) else { continue }
                let whole = String(t[r]).trimmingCharacters(in: .whitespaces), file = String(t[r1])
                for cand in [whole, file] {
                    guard let p = resolve(cand, dir), !seen.contains(p), let at = text(p, max: 200_000) else { continue }
                    seen.insert(p)
                    if keysOrClicks(at) { touches = true }
                    for a in apps(in: at) where !found.contains(a) { found.append(a) }
                }
            }
            if found.isEmpty { found.append("") }
        }
        if touches { return ScreenHit(kind: .takeover, note: "\(name): keys/clicks", app: found.first ?? "", script: true) }
        guard let app = found.first else { return nil }
        let names = found.filter { !$0.isEmpty }
        return ScreenHit(kind: .appControl, note: names.isEmpty ? "\(name) runs AppleScript" : "\(name) drives " + names.prefix(3).joined(separator: ", "),
                         app: app, script: true)
    }

    /// The strongest screen or app use in a shell command.
    static func command(_ c: String, cwd: String?, depth: Int = 0) -> ScreenHit? {
        var best: ScreenHit?
        func take(_ h: ScreenHit?) { if let h, h.rank > (best?.rank ?? 0) { best = h } }
        var dir = cwd
        var vars = ["HOME": NSHomeDirectory()]
        for seg in segments(c) {
            vars["PWD"] = dir
            // NAME=value on its own sets a shell variable for the commands after it.
            if seg.allSatisfy({ $0.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil }) {
                for a in seg { let kv = a.split(separator: "=", maxSplits: 1); vars[String(kv[0])] = kv.count > 1 ? expand(String(kv[1]), vars) : "" }
                continue
            }
            let w = strip(seg).map { expand($0, vars) }
            guard let head = w.first else { continue }
            let b = base(head)
            if b == "cd" { if w.count > 1, let d = resolve(w[1], dir) { dir = d }; continue }
            if b == "safari-control" {
                guard let steps = ToolKind.safariSteps("\"" + head + "\"") else { take(ScreenHit(kind: .takeover, note: "Safari control", app: "Safari")); continue }
                let kind: ToolKind = steps.contains(where: ToolKind.safariTouch.contains) ? .takeover
                    : steps.contains(where: ToolKind.safariApp.contains) ? .appControl : .observe
                var seen: [String] = []
                for st in steps where !seen.contains(st) { seen.append(st) }
                take(ScreenHit(kind: kind, note: "Safari: " + seen.prefix(6).joined(separator: ", "), app: "Safari"))
                continue
            }
            if b == "cliclick" { take(ScreenHit(kind: .takeover, note: "cliclick: mouse/keys")); continue }
            if b == "screencapture" { take(ScreenHit(kind: .observe, note: "Screenshot")); continue }
            if b == "osascript" {
                var lines: [String] = [], file: String?
                var i = 1
                while i < w.count {
                    if w[i] == "-e", i + 1 < w.count { lines.append(w[i + 1]); i += 2; continue }
                    if w[i] == "-l" || w[i] == "-s" { i += 2; continue }
                    if w[i].hasPrefix("-") { i += 1; continue }
                    file = w[i]; break
                }
                if !lines.isEmpty { take(appleScript(lines.joined(separator: "\n"))) }
                else if let f = file, let p = resolve(f, dir) { take(scriptFile(p) ?? ScreenHit(kind: .appControl, note: "AppleScript: " + base(f), script: true)) }
                continue
            }
            if isInterpreter(b) {
                var i = 1
                while i < w.count, w[i].hasPrefix("-") {
                    if ["-c", "-e"].contains(w[i]) {
                        // Shell given a command string: look inside it. (python -c / node -e code isn't read.)
                        if ["bash", "sh", "zsh"].contains(b), i + 1 < w.count, depth < 2 { take(command(w[i + 1], cwd: dir, depth: depth + 1)) }
                        i = w.count; break
                    }
                    if w[i] == "-m" { i = w.count; break }
                    i += 1
                }
                if i < w.count, let p = resolve(w[i], dir) { take(Fusion.filter(scriptFile(p), args: w[(i + 1)...])) }
                continue
            }
            // A script run directly: ./push.sh, /path/tool.py
            let ext = (head as NSString).pathExtension.lowercased()
            if scriptExts.contains(ext) || head.hasPrefix("./"), let p = resolve(head, dir) { take(Fusion.filter(scriptFile(p), args: w.dropFirst())) }
        }
        return best
    }
}

extension Monitor {
    /// Claude is about to act in an app without the mouse. Returns true when the hook's reply is held back (heads-up
    /// before the first action of a stint).
    func appAction(_ s: Session, app: String, _ label: String, _ detail: String, limit: Double,
                   respond: @escaping (String) -> Void) -> Bool {
        guard settings.appWarn else { return false }
        let now = Date()
        let starting = !appUse.active
        if starting {
            beginAppUse(s, app: app, label, detail, limit: limit)
        } else if !app.isEmpty && app != appUse.app {
            appUse.app = app
            sound("Tink")
            speak("Now using \(app).", "screen", .urgent)
            push(s, nil, "APP", "appControl", "Claude is using \(app)", detail.isEmpty ? label : detail)
        }
        appUse.sessionId = s.id
        appUse.inflight += 1
        appUse.lastActivity = now
        appUse.label = label
        appUse.detail = detail
        appUse.limit = starting ? limit : max(appUse.limit, limit)
        let lead = settings.appLead
        guard starting, lead > 0, replay == nil else { return false }
        appUse.armingUntil = now.addingTimeInterval(lead)
        DispatchQueue.main.asyncAfter(deadline: .now() + lead) { [weak self] in
            self?.appUse.armingUntil = nil
            respond("")
            self?.notifyChanged()
        }
        return true
    }

    func appActionDone() {
        guard appUse.active else { return }
        appUse.inflight = max(0, appUse.inflight - 1)
        appUse.lastActivity = Date()
    }

    func beginAppUse(_ s: Session, app: String, _ label: String, _ detail: String, limit: Double) {
        let again = appUse.returnedApp == app && (appUse.returnedAt.map { Date().timeIntervalSince($0) < 60 } ?? false)
        appUse.active = true
        appUse.app = app
        appUse.sessionId = s.id
        appUse.since = Date()
        appUse.lastActivity = Date()
        appUse.limit = limit
        sound("Tink")
        // Back within a minute of letting go: the pill and sound are enough, no second spoken warning.
        if !again {
            speak(app.isEmpty ? "Heads up. I'm using one of your apps. Please leave it to me for a moment."
                              : "Heads up. I'm using \(app). Please leave it to me for a moment.", "screen", .urgent)
        }
        push(s, nil, "APP", "appControl", "Claude is using \(app.isEmpty ? "an app" : app)", detail.isEmpty ? label : detail)
    }

    func endAppUse(note: String = "") {
        guard appUse.active else { return }
        let app = appUse.app
        appUse.active = false
        appUse.inflight = 0
        appUse.armingUntil = nil
        appUse.returnedAt = Date()
        appUse.returnedApp = app
        if let sid = appUse.sessionId, let s = sessions[sid] {
            s.inflight = s.inflight.filter { $0.value.kind != .appControl }
            s.recompute()
            push(s, nil, "APP✓", "release", "\(app.isEmpty ? "The app" : app) is yours again", note)
        }
        sound("Pop")
        speak("\(app.isEmpty ? "Your app" : app) is yours again.", "screen")
        notifyChanged()
    }

    /// Called every tick: ends finished or quiet stints.
    func appUseTick(_ now: Date) -> Bool {
        guard appUse.active else { return appUse.returnedAt.map { now.timeIntervalSince($0) < 3 } ?? false }
        let quiet = now.timeIntervalSince(appUse.lastActivity)
        let s = appUse.sessionId.flatMap { sessions[$0] }
        let silent = s.map { now.timeIntervalSince($0.lastEvent) } ?? quiet
        if appUse.inflight == 0, let s, [.done, .idle, .error, .ended].contains(s.effectivePhase) { endAppUse() }   // reply finished
        else if appUse.inflight == 0 && quiet > settings.appHold { endAppUse() }
        else if appUse.inflight > 0 && silent > appUse.limit { endAppUse(note: "App action never reported back (interrupted?)") }
        return true
    }

    /// What the pill and HUD panel say.
    var appTitle: String {
        guard appUse.active else { return "" }
        let name = appUse.app.isEmpty ? "AN APP" : appUse.app.uppercased()
        return appUse.armingUntil.map({ $0 > Date() }) == true ? "CLAUDE IS ABOUT TO USE \(name)" : "CLAUDE IS USING \(name)"
    }

    var appSnapshot: [String: Any] {
        ["active": appUse.active, "app": appUse.app, "executing": appUse.inflight > 0, "title": appTitle,
         "arming": appUse.armingUntil.map { $0 > Date() } ?? false,
         "since": appUse.since.map(ms) ?? 0, "lastActivity": ms(appUse.lastActivity), "label": appUse.label, "detail": appUse.detail,
         "session": appUse.sessionId.flatMap { sessions[$0]?.name } ?? "",
         "returnedAt": appUse.returnedAt.map(ms) ?? 0, "returnedApp": appUse.returnedApp, "warn": settings.appWarn]
    }
}

/// Claude working in Autodesk Fusion through its MCP server (127.0.0.1:27182): the fusion_mcp_* tools (the prefix
/// depends on the client, e.g. mcp__Autodesk_Fusion__fusion_mcp_execute) and scripts that call the server directly
/// (fusion_mcp_bridge.py, pipeline/job scripts). Fusion runs those on its own main thread, so the person's clicks
/// and the script fight over the open design: heads-up like any other app. API-doc lookups don't touch Fusion.
enum Fusion {
    /// The name macOS gives the running app (matches its windows for the per-display heads-up).
    static let app = "Autodesk Fusion"
    static let marker = "__fusion_mcp_"
    /// fusion_mcp_read queries that only read docs or account data, not the open design.
    static let quietReads: Set<String> = ["apiDocumentation", "licensing", "projects"]

    /// "execute", "read", "update" … for a Fusion MCP tool, nil for anything else.
    static func op(_ tool: String) -> String? {
        guard tool.hasPrefix("mcp__"), let r = tool.range(of: marker, options: .backwards) else { return nil }
        return String(tool[r.upperBound...])
    }

    static func screen(_ op: String, _ input: [String: Any]) -> ScreenHit {
        let q = input["queryType"] as? String ?? ""
        if op == "read", quietReads.contains(q) { return ScreenHit(kind: .mcp, note: q) }
        // A script can run for minutes with no other hook event: give it the long limit, not the 90 s for a click.
        return ScreenHit(kind: .appControl, note: note(op, input), app: app, script: op == "execute")
    }

    static func note(_ op: String, _ i: [String: Any]) -> String {
        let obj = i["object"] as? [String: Any] ?? [:]
        switch op {
        case "execute":
            let ft = i["featureType"] as? String ?? "script"
            let ro = (obj["readOnly"] as? Bool ?? i["readOnly"] as? Bool) == true
            let what = ft == "script" ? "Fusion script" : "Fusion \(ft)" + ((obj["operation"] as? String).map { " \($0)" } ?? "")
            return what + (ro ? " (read-only)" : "")
        case "read":
            let q = i["queryType"] as? String ?? "query"
            return "Fusion \(q)" + ((i["operation"] as? String).map { " \($0)" } ?? "")
        case "update": return "Fusion " + (i["operation"] as? String ?? (i["updateType"] as? String) ?? "update")
        default: return "Fusion \(op)"
        }
    }

    /// A script's text talks to the Fusion MCP server.
    static func drives(_ t: String) -> Bool {
        t.range(of: #"(127\.0\.0\.1|localhost):27182"#, options: .regularExpression) != nil
            || t.contains("fusion_mcp_execute") || t.contains("fusion_mcp_bridge.py")
    }

    /// The bridge's `read '{"queryType":"apiDocumentation",…}'` only looks up docs: not using Fusion.
    static func filter(_ h: ScreenHit?, args: ArraySlice<String>) -> ScreenHit? {
        guard let h, h.app == app, args.first == "read" else { return h }
        let rest = args.dropFirst().joined(separator: " ")
        return quietReads.contains(where: { rest.contains("\"\($0)\"") }) ? nil : h
    }
}

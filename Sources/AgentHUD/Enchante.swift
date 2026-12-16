import AppKit
import Foundation

/// Enchanté is its own chat app, not Claude Code: it sends no hook events. It does write every chat as a JSONL
/// transcript (prompts, Claude's replies and tool calls, "end_turn" when a reply is finished) in
///   ~/Library/Application Support/Enchanté/transcripts/<chat id>.jsonl
/// (its background one-shot jobs go to transcripts/runs/, which we skip). The HUD follows those files.
final class EnchanteChat {
    let path: String
    let sid: String
    var offset: UInt64 = 0
    var buffer = Data()
    init(path: String, sid: String) { self.path = path; self.sid = sid }
}

extension Monitor {
    static let enchanteBundleId = "com.apple.internal.enchante"
    static var enchanteDefaultDir: String { NSHomeDirectory() + "/Library/Application Support/Enchanté/transcripts" }

    /// Looks for Enchanté chats that changed in the last 30 minutes and reads what they added.
    func scanEnchante(now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: enchanteDir) else { return }
        var dirty = false
        for n in names where n.hasSuffix(".jsonl") {
            let p = enchanteDir + "/" + n
            guard let attrs = try? fm.attributesOfItem(atPath: p), let size = (attrs[.size] as? NSNumber)?.uint64Value,
                  let mtime = attrs[.modificationDate] as? Date else { continue }
            let sid = "enchante-" + String(n.dropLast(6))
            if let c = enchanteChats[sid] {
                if size != c.offset || sessions[sid] == nil { if readEnchante(c, size: size, mtime: mtime, first: false) { dirty = true } }
                continue
            }
            guard now.timeIntervalSince(mtime) < 1800 else { continue }
            let c = EnchanteChat(path: p, sid: sid)
            enchanteChats[sid] = c
            if readEnchante(c, size: size, mtime: mtime, first: true) { dirty = true }
        }
        // Enchanté quit mid-reply: its chats can't still be working.
        if !enchanteChats.isEmpty, !enchanteRunning() {
            for c in enchanteChats.values {
                guard let s = sessions[c.sid], ![.done, .idle, .ended, .error].contains(s.phase) else { continue }
                s.inflight.removeAll(); s.setPhase(.done)
                push(s, nil, "NOTE", "session", "Enchanté is not running", "this chat is no longer working")
                dirty = true
            }
        }
        if dirty { notifyChanged() }
    }

    /// Reads new lines. On first sight only the last part of the file is read, to learn the chat's current state and show
    /// its last few lines; after that, every new line counts.
    @discardableResult
    func readEnchante(_ c: EnchanteChat, size: UInt64, mtime: Date, first: Bool) -> Bool {
        guard let fh = FileHandle(forReadingAtPath: c.path) else { return false }
        defer { try? fh.close() }
        let s = sessions[c.sid] ?? {
            let n = Session(id: c.sid); n.app = "Enchanté"; n.label = "Enchanté"
            sessions[c.sid] = n; return n
        }()
        if size < c.offset { c.offset = 0; c.buffer = Data() }   // rewritten
        var start = c.offset
        if first {
            if s.chatTitle.isEmpty { s.chatTitle = enchanteTitle(c.path, size: size) }
            start = size > 512 << 10 ? size - (512 << 10) : 0
        }
        try? fh.seek(toOffset: start)
        let chunk = (try? fh.read(upToCount: Int(min(size - start, 16 << 20)))) ?? Data()
        c.offset = start + UInt64(chunk.count)
        var data = c.buffer + chunk
        c.buffer = Data()
        if first && start > 0, let nl = data.firstIndex(of: 0x0A) { data.removeSubrange(data.startIndex...nl) }   // partial first line
        if first { replay = [] }
        var any = false
        while let nl = data.firstIndex(of: 0x0A) {
            let line = data.subdata(in: data.startIndex..<nl)
            data.removeSubrange(data.startIndex...nl)
            guard !line.isEmpty, let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            enchanteRecord(s, d, live: !first)
            any = true
        }
        c.buffer = data
        if first {
            // Show the last few lines of history (with their own times), then go live.
            let items = replay ?? []
            replay = nil
            for f in items.suffix(14) { pushItem(f) }
            s.lastEvent = mtime
            s.phaseSince = mtime
            eventCount += items.count
        } else if any {
            s.lastEvent = Date()
        }
        if any { s.syncShown() }
        return any || first
    }

    private func enchanteTitle(_ path: String, size: UInt64) -> String {
        guard size < 48 << 20, let data = FileManager.default.contents(atPath: path) else { return "" }
        if let r = data.range(of: Data("\"aiTitle\":\"".utf8), options: .backwards) {
            let a = data[..<r.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let b = data[r.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
            if let o = try? JSONSerialization.jsonObject(with: data.subdata(in: a..<b)) as? [String: Any], let t = o["aiTitle"] as? String, !t.isEmpty { return oneLine(t, 80) }
        }
        for l in data.split(separator: 0x0A).prefix(200) {
            guard l.range(of: Data("\"type\":\"user\"".utf8)) != nil,
                  let o = try? JSONSerialization.jsonObject(with: Data(l)) as? [String: Any],
                  let t = (o["message"] as? [String: Any])?["content"] as? String else { continue }
            let said = promptText(t)
            if !said.isEmpty { return oneLine(said, 80) }
        }
        return ""
    }

    /// Enchanté's tool names ("native-tools___bash") in the HUD's terms ("Bash"), so they read the same as Claude Code's.
    static func enchanteTool(_ name: String) -> String {
        let short = name.hasPrefix("native-tools___") ? String(name.dropFirst("native-tools___".count)) : name
        switch short {
        case "bash", "shell": return "Bash"
        case "file_read", "read_file": return "Read"
        case "file_write", "write_file": return "Write"
        case "file_edit", "edit_file": return "Edit"
        case "web_fetch": return "WebFetch"
        case "web_search": return "WebSearch"
        case "agent_skills": return "Skill"
        default:
            if name.hasPrefix("native-tools___") { return "mcp__enchante__" + short }
            return name.contains("___") ? "mcp__" + name.replacingOccurrences(of: "___", with: "__") : name
        }
    }

    /// One Enchanté transcript record -> the same states and feed lines as a Claude Code chat.
    func enchanteRecord(_ s: Session, _ d: [String: Any], live: Bool) {
        let at: Date? = live ? nil : (d["timestamp"] as? String).flatMap { ISO8601DateFormatter.withFraction.date(from: $0) }
        if let cwd = d["cwd"] as? String, !cwd.isEmpty { s.cwd = cwd }
        switch d["type"] as? String ?? "" {
        case "ai-title":
            if let t = d["aiTitle"] as? String, !t.isEmpty { s.chatTitle = oneLine(t, 80) }
        case "user":
            let m = d["message"] as? [String: Any] ?? [:]
            if let text = m["content"] as? String {
                let said = promptText(text)
                guard !said.isEmpty else { return }
                s.inflight.removeAll()
                s.lastPrompt = oneLine(said, 400); s.lastPromptAt = at ?? Date()
                if s.chatTitle.isEmpty { s.chatTitle = oneLine(said, 80) }
                s.lastNarration = ""; s.lastMessage = ""; s.waitReason = ""
                s.setPhase(.thinking)
                push(s, nil, "PROMPT", "user", "You", s.lastPrompt, at: at)
            } else if let blocks = m["content"] as? [[String: Any]] {
                for b in blocks where b["type"] as? String == "tool_result" {
                    if let id = b["tool_use_id"] as? String, let t = s.inflight.removeValue(forKey: id),
                       live, t.kind == .takeover || t.kind == .appControl { screenActionDone(); if t.kind == .appControl { appActionDone() } }
                    if b["is_error"] as? Bool == true { s.errorCount += 1 }
                }
                if s.inflight.isEmpty, ![.done, .ended].contains(s.phase) { s.setPhase(.thinking) }
                s.recompute()
            }
        case "assistant":
            let m = d["message"] as? [String: Any] ?? [:]
            let stop = d["stop_reason"] as? String ?? (m["stop_reason"] as? String ?? "")
            if let u = usageTokens(d) { s.tokens = u.tokens; s.tokensModel = u.model; s.tokensAt = Date() }
            // An "interrupted" record repeats older content: only its meaning (the reply stopped) counts.
            if stop != "interrupted", let blocks = m["content"] as? [[String: Any]] {
                for b in blocks {
                    switch b["type"] as? String ?? "" {
                    case "text":
                        let raw = b["text"] as? String ?? ""
                        if raw.hasPrefix("<think") || raw.hasPrefix("<tool-call") { continue }
                        let text = clean(raw)
                        guard !text.isEmpty else { continue }
                        s.lastNarration = oneLine(text, 400); s.narrationAt = at ?? Date()
                        if stop == "end_turn" { s.lastMessage = oneLine(text, 280) }
                        push(s, nil, "SAY", "narration", "Claude", text, max: 700, at: at)
                    case "tool_use":
                        let tool = Self.enchanteTool(b["name"] as? String ?? "?")
                        var input = b["input"] as? [String: Any] ?? [:]
                        if input["file_path"] == nil, let p = input["path"] { input["file_path"] = p }
                        let hit = ToolKind.screen(tool, input: input, cwd: s.cwd.isEmpty ? nil : s.cwd)
                        let (kind, note) = (hit.kind, hit.note)
                        let label = Self.label(tool), base = Self.detail(tool, input)
                        let detail = note.isEmpty ? base : base.isEmpty ? note : "\(base) · \(note)"
                        s.toolCount += 1
                        s.kindCounts[kind.rawValue, default: 0] += 1
                        s.inflight[b["id"] as? String ?? UUID().uuidString] = Inflight(label: label, detail: detail, kind: kind, start: at ?? Date())
                        push(s, nil, "TOOL", kind.rawValue, label, detail, at: at)
                        // Enchanté sends no hooks, so it can't be held back; the screen warning lights up as soon as its log
                        // shows a mouse/keyboard action, and the screen is handed back when that action reports back.
                        if live, kind == .takeover { beginControl(s, label, detail) }
                        // Working in an app without the mouse (Safari by script, AppleScript): the app heads-up.
                        if live, kind == .appControl { _ = appAction(s, app: hit.app, label, detail, limit: hit.script ? 960 : 90) { _ in } }
                    default: break
                    }
                }
            }
            switch stop {
            case "end_turn", "stop_sequence", "max_tokens", "refusal":
                s.inflight.removeAll(); s.waitReason = ""
                s.setPhase(.done)
                push(s, nil, "DONE", "stop", "Turn complete", "", at: at)
                if live { onSpeakDone(s) }
            case "interrupted":
                s.inflight.removeAll()
                s.setPhase(.done)
                push(s, nil, "DONE", "stop", "Turn complete", "Stopped before the end", at: at)
            case "tool_use": s.recompute()
            default: if s.phase == .idle || s.phase == .done { s.setPhase(.thinking) }
            }
        default: break
        }
    }
}

extension ISO8601DateFormatter {
    static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
}

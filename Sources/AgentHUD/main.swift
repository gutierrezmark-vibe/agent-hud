import AppKit
import WebKit

let PORT: UInt16 = 47823

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, WKUIDelegate {
    let monitor = Monitor()
    let server = HTTPServer(port: PORT)
    let overlay = OverlayController()
    let voice = Voice()
    var streams: [HTTPClient] = []
    var statusItem: NSStatusItem!
    var window: NSWindow?
    var webRoot: URL!
    var prevPhases: [String: Phase] = [:]
    var toastExpiry: [String: Date] = [:]
    var lastSnapshotJSON = ""
    var pinMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ note: Notification) {
        webRoot = Self.findWebRoot()
        monitor.onChange = { [weak self] in self?.refresh() }
        monitor.onFeed = { [weak self] item in self?.broadcast("feed", item.json) }
        monitor.onSpeak = { [weak self] text, cat, prio in self?.voice.say(text, category: cat, prio) }
        voice.countdown = monitor.settings.countdown
        voice.onChange = { [weak self] in self?.refresh() }
        voice.start()
        overlay.onGo = { [weak self] in self?.monitor.resolveGate(proceed: true) }
        overlay.onBlock = { [weak self] in self?.monitor.resolveGate(proceed: false) }
        server.handler = { [weak self] req, client in self?.route(req, client) }
        do { try server.start() } catch {
            let a = NSAlert(); a.messageText = "AgentHUD could not listen on port \(PORT)"; a.informativeText = "\(error)"; a.runModal()
        }
        setupStatusItem()
        setupMainMenu()
        if !CommandLine.arguments.contains("--background") { showHUD() }
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.streams.forEach { $0.sendComment() } }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.sweepToasts() }
        monitor.startChromeWatch()
        // Watching the Claude in Chrome side panel needs Accessibility: ask once; the menu can ask again.
        if monitor.settings.chromeWatch, !ChromeBar.trusted, !UserDefaults.standard.bool(forKey: "askedAccessibility") {
            UserDefaults.standard.set(true, forKey: "askedAccessibility")
            ChromeBar.askForAccess()
        }
        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) { voice.stop() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showHUD(); return true
    }

    static func findWebRoot() -> URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("web"), FileManager.default.fileExists(atPath: r.appendingPathComponent("index.html").path) { return r }
        // Development: binary lives in .build/<config>/AgentHUD, web/ sits at the package root.
        var u = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<5 {
            let c = u.appendingPathComponent("web")
            if FileManager.default.fileExists(atPath: c.appendingPathComponent("index.html").path) { return c }
            u.deleteLastPathComponent()
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("web")
    }

    // MARK: HTTP routing

    func route(_ req: HTTPRequest, _ c: HTTPClient) {
        let host = req.headers["host"] ?? ""
        guard host == "127.0.0.1:\(PORT)" || host == "localhost:\(PORT)" else { c.respond(403, text: "bad host"); return }
        switch (req.method, req.path) {
        case ("POST", "/hook"):
            guard req.headers["x-agenthud"] != nil else { c.respond(403, text: "missing header"); return }
            guard let j = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] else { c.respond(200, text: ""); return }
            monitor.ingest(j) { body in c.respond(200, "application/json", Data(body.utf8)) }
        case ("POST", "/usage"):
            guard req.headers["x-agenthud"] != nil else { c.respond(403, text: "missing header"); return }
            if let j = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] { monitor.ingestUsage(j) }
            c.respond(204)
        case ("POST", "/control"):
            guard req.headers["x-agenthud"] != nil else { c.respond(403, text: "missing header"); return }
            let j = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            control(j["action"] as? String ?? "", j["value"])
            c.respond(200, "application/json", json(fullSnapshot()))
        case ("GET", "/state"):
            c.respond(200, "application/json", json(["snapshot": fullSnapshot(), "feed": monitor.feedJSON()]))
        case ("GET", "/stream"):
            c.startStream()
            streams.append(c)
            c.onClose = { [weak self, weak c] in self?.streams.removeAll { $0 === c } }
            c.sendEvent("snapshot", String(data: json(fullSnapshot()), encoding: .utf8) ?? "{}")
        case ("GET", _):
            serveStatic(req.path, c)
        default:
            c.respond(405, text: "method")
        }
    }

    func serveStatic(_ path: String, _ c: HTTPClient) {
        let rel = path == "/" ? "index.html" : String(path.dropFirst())
        guard !rel.contains("..") else { c.respond(403, text: "no"); return }
        let url = webRoot.appendingPathComponent(rel)
        guard let data = try? Data(contentsOf: url) else { c.respond(404, text: "not found"); return }
        let types = ["html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8",
                     "svg": "image/svg+xml", "png": "image/png", "json": "application/json", "woff2": "font/woff2"]
        c.respond(200, types[url.pathExtension] ?? "application/octet-stream", data)
    }

    func control(_ action: String, _ value: Any?) {
        switch action {
        case "go": monitor.resolveGate(proceed: true)
        case "block": monitor.resolveGate(proceed: false)
        case "release": monitor.endControl()
        case "gate": monitor.settings.gateEnabled = (value as? Bool) ?? !monitor.settings.gateEnabled
        case "sounds": monitor.settings.sounds = (value as? Bool) ?? !monitor.settings.sounds
        case "overlay": monitor.settings.overlay = (value as? Bool) ?? !monitor.settings.overlay
        case "toasts": monitor.settings.toasts = (value as? Bool) ?? !monitor.settings.toasts
        case "pinned": monitor.settings.pinned = (value as? Bool) ?? !monitor.settings.pinned; applyPinned()
        case "countdown": if let v = value as? Double { monitor.settings.countdown = min(10, max(1, v)); voice.countdown = monitor.settings.countdown; voice.prewarm() }
        case "voice": voice.enabled = (value as? Bool) ?? !voice.enabled
        case "voiceName": if let v = value as? String { voice.voiceName = v; voice.sayNow("Voice set.", .urgent) }
        case "voiceSpeed": if let v = value as? Double { voice.speed = min(1.5, max(0.7, v)) }
        case "voiceEvent":
            if let v = value as? [String: Any], let k = v["name"] as? String, let on = v["on"] as? Bool {
                var e = voice.events; e[k] = on; voice.events = e
            }
        case "voiceTest": voice.sayNow("Agent HUD online. All systems nominal.", .urgent)
        case "hold": if let v = value as? Double { monitor.settings.holdSeconds = min(120, max(5, v)) }
        case "chromeWatch": monitor.settings.chromeWatch = (value as? Bool) ?? !monitor.settings.chromeWatch
            if monitor.settings.chromeWatch, !ChromeBar.trusted { ChromeBar.askForAccess() }
        case "chromeLead": if let v = value as? Double { monitor.settings.chromeLead = min(5, max(0, v)) }
        case "chromeAccess": ChromeBar.askForAccess()
        case "chromeRelease": monitor.endChrome()
        case "appWarn": monitor.settings.appWarn = (value as? Bool) ?? !monitor.settings.appWarn
            if !monitor.settings.appWarn { monitor.endAppUse() }
        case "appLead": if let v = value as? Double { monitor.settings.appLead = min(5, max(0, v)) }
        case "appRelease": monitor.endAppUse(note: "you took it back")
        default: break
        }
        refresh()
    }

    func fullSnapshot() -> [String: Any] {
        var s = monitor.snapshot()
        s["voice"] = voice.snapshot
        return s
    }

    func json(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8) }

    func broadcast(_ name: String, _ o: Any) {
        guard !streams.isEmpty, let s = String(data: json(o), encoding: .utf8) else { return }
        streams.forEach { $0.sendEvent(name, s) }
    }

    // MARK: refresh → overlay, menu bar, HUD

    func refresh() {
        let snap = fullSnapshot()
        if let s = String(data: json(snap), encoding: .utf8) { streams.forEach { $0.sendEvent("snapshot", s) } }
        updateOverlay()
        updateStatusItem()
    }

    func updateOverlay() {
        let m = overlay.model
        let on = monitor.settings.overlay
        m.edgeGlow = on
        if let g = monitor.activeGate {
            m.gateActive = true
            m.gateRemaining = g.remaining; m.gateFull = g.full; m.gateBusy = g.userBusy
            m.gateWaited = Date().timeIntervalSince(g.started)
            m.gateLabel = g.label; m.gateDetail = g.detail
            m.gateSession = monitor.sessions[g.sessionId]?.name ?? ""
        } else { m.gateActive = false }
        let c = monitor.control
        m.controlActive = c.active && on
        m.controlExecuting = c.inflight > 0
        m.controlLabel = c.detail.isEmpty ? c.label : c.detail
        m.controlQuiet = Date().timeIntervalSince(c.lastActivity)
        m.holdSeconds = monitor.settings.holdSeconds
        if on, let r = c.returnedAt, Date().timeIntervalSince(r) < 3 { if m.returnedAt != r { m.returnedAt = r } }
        let ch = monitor.chrome
        m.chromeActive = ch.active && on
        m.chromeArming = ch.armingUntil.map { $0 > Date() } ?? false
        m.chromeTitle = monitor.chromeTitle
        m.chromeExecuting = ch.inflight > 0 || ch.sessionId == Monitor.chromeSid
        m.chromeLabel = ch.detail.isEmpty ? ch.label : ch.detail
        m.chromeSource = ch.sessionId == Monitor.chromeSid ? "side panel" : (ch.sessionId.flatMap { monitor.sessions[$0]?.name } ?? "")
        if on, let r = ch.returnedAt, Date().timeIntervalSince(r) < 3 { if m.chromeReturnedAt != r { m.chromeReturnedAt = r } }
        // Light only the display(s) showing that app (Safari on display 2 → display 2), looked up while it's in use.
        if ch.active && on {
            let d = AppDisplays.of(app: "Google Chrome", bundleIds: ChromeBar.bundleIds)
            if d != m.chromeDisplays { m.chromeDisplays = d }
        }
        let au = monitor.appUse
        if au.active && on {
            let d = AppDisplays.of(app: au.app, bundleIds: au.app == "Safari" ? ["com.apple.Safari"] : [])
            if d != m.appDisplays { m.appDisplays = d }
        }
        m.appActive = au.active && on
        m.appArming = au.armingUntil.map { $0 > Date() } ?? false
        m.appTitle = monitor.appTitle
        m.appExecuting = au.inflight > 0
        m.appLabel = au.detail.isEmpty ? au.label : au.detail
        m.appSource = au.sessionId.flatMap { monitor.sessions[$0]?.name } ?? ""
        if on, let r = au.returnedAt, Date().timeIntervalSince(r) < 3 { if m.appReturnedAt != r { m.appReturnedName = au.returnedApp; m.appReturnedAt = r } }

        // Toasts: one per session that needs you; short-lived ones for finished/failed turns.
        var toasts: [Toast] = []
        for s in monitor.sessions.values.sorted(by: { $0.started < $1.started }) {
            let prev = prevPhases[s.id]
            let ph = s.effectivePhase
            if prev != ph {
                if ph == .done && prev != nil && prev != .idle { toastExpiry[s.id] = Date().addingTimeInterval(6) }
                if ph == .error { toastExpiry[s.id] = Date().addingTimeInterval(10) }
                prevPhases[s.id] = ph
            }
            if s.phase == .waiting {
                toasts.append(Toast(id: s.id, kind: "waiting", title: "CLAUDE NEEDS YOU · \(s.name.uppercased())",
                                    body: s.waitReason.isEmpty ? "Waiting for your response" : s.waitReason, expires: nil))
            } else if (ph == .done || ph == .error), let e = toastExpiry[s.id], e > Date() {
                toasts.append(Toast(id: s.id, kind: ph == .done ? "done" : "error",
                                    title: ph == .done ? "TASK COMPLETE · \(s.name.uppercased())" : "TURN FAILED · \(s.name.uppercased())",
                                    body: s.lastMessage.isEmpty ? "Ready for your next message" : s.lastMessage, expires: e))
            }
        }
        let shown = monitor.settings.toasts ? Array(toasts.prefix(4)) : []
        if shown != m.toasts { m.toasts = shown }
        overlay.update()
    }

    func sweepToasts() {
        if !overlay.model.toasts.isEmpty || overlay.model.returnedAt != nil || overlay.model.chromeReturnedAt != nil || overlay.model.chromeActive
            || overlay.model.appReturnedAt != nil || overlay.model.appActive { updateOverlay() }
    }

    // MARK: menu bar

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = monitor.settings
        menu.addItem(withTitle: "Status: \(monitor.globalTitle)", action: nil, keyEquivalent: "").isEnabled = false
        for sess in monitor.sessions.values.sorted(by: { $0.started < $1.started }) where sess.phase != .ended {
            let p = sess.effectivePhase
            let state = p == .agents ? "reply done, still running \(sess.waitingOn)"
                : sess.waitingOn.isEmpty ? p.title.lowercased() : "\(p.title.lowercased()) · \(sess.waitingOn) running"
            let app = sess.app.isEmpty ? "" : " (\(sess.app))"
            let i = menu.addItem(withTitle: "   \(sess.chatTitle.isEmpty ? sess.name : sess.chatTitle)\(app) — \(state)", action: nil, keyEquivalent: "")
            i.isEnabled = false
        }
        menu.addItem(.separator())
        menu.addItem(item("Open HUD", #selector(openHUD), key: "h"))
        menu.addItem(item("Open HUD in Browser", #selector(openInBrowser)))
        menu.addItem(item("Keep HUD Always on Top", #selector(togglePinned), on: s.pinned))
        menu.addItem(.separator())
        menu.addItem(item("Warn Before Claude Takes the Screen", #selector(toggleGate), on: s.gateEnabled))
        let cd = NSMenu()
        for v in [2.0, 3.0, 5.0, 8.0] {
            let i = item("\(Int(v)) seconds", #selector(setCountdown(_:)), on: s.countdown == v); i.tag = Int(v); cd.addItem(i)
        }
        let cdi = NSMenuItem(title: "Countdown", action: nil, keyEquivalent: ""); cdi.submenu = cd; menu.addItem(cdi)
        menu.addItem(item("Screen-Edge Glow", #selector(toggleOverlay), on: s.overlay))
        menu.addItem(item("Pop-up Alerts", #selector(toggleToasts), on: s.toasts))
        menu.addItem(item("Sounds", #selector(toggleSounds), on: s.sounds))
        menu.addItem(item("Voice" + (voice.engine == "kokoro" ? " (Kokoro)" : voice.engine == "starting" ? " (starting…)" : " (system)"), #selector(toggleVoice), on: voice.enabled))
        if monitor.control.active { menu.addItem(item("Mark Screen as Mine Again", #selector(releaseControl))) }
        menu.addItem(.separator())
        menu.addItem(item("Watch Claude in Chrome", #selector(toggleChromeWatch), on: s.chromeWatch))
        if s.chromeWatch && !ChromeBar.trusted {
            menu.addItem(item("   Allow Accessibility (to see the Chrome side panel)…", #selector(askChromeAccess)))
        }
        menu.addItem(item("Pause Before Claude Starts Using Chrome", #selector(toggleChromeLead), on: s.chromeLead > 0))
        if monitor.chrome.active { menu.addItem(item("Mark Chrome as Mine Again", #selector(releaseChrome))) }
        menu.addItem(.separator())
        menu.addItem(item("Warn When Claude Uses an App (Safari, scripts)", #selector(toggleAppWarn), on: s.appWarn))
        menu.addItem(item("Pause Before Claude Starts Using an App", #selector(toggleAppLead), on: s.appLead > 0))
        if monitor.appUse.active {
            menu.addItem(item("Mark \(monitor.appUse.app.isEmpty ? "the App" : monitor.appUse.app) as Mine Again", #selector(releaseApp)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Quit AgentHUD", #selector(quit), key: "q"))
    }

    func item(_ title: String, _ sel: Selector, key: String = "", on: Bool? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        if let on { i.state = on ? .on : .off }
        return i
    }

    @objc func openHUD() { showHUD() }
    @objc func openInBrowser() { NSWorkspace.shared.open(URL(string: "http://127.0.0.1:\(PORT)/")!) }
    @objc func toggleGate() { control("gate", nil) }
    @objc func toggleOverlay() { control("overlay", nil) }
    @objc func toggleToasts() { control("toasts", nil) }
    @objc func toggleSounds() { control("sounds", nil) }
    @objc func togglePinned() { control("pinned", nil) }
    @objc func toggleVoice() { control("voice", nil) }
    @objc func toggleChromeWatch() { control("chromeWatch", nil) }
    @objc func askChromeAccess() { control("chromeAccess", nil) }
    @objc func toggleAppWarn() { control("appWarn", nil) }
    @objc func toggleAppLead() { control("appLead", monitor.settings.appLead > 0 ? 0.0 : 1.5) }
    @objc func releaseApp() { control("appRelease", nil) }
    @objc func toggleChromeLead() { control("chromeLead", monitor.settings.chromeLead > 0 ? 0.0 : 1.5) }
    @objc func releaseChrome() { control("chromeRelease", nil) }

    /// Floating level keeps the HUD above normal windows; it also follows you across Spaces and full-screen apps.
    func applyPinned() {
        guard let w = window else { return }
        let on = monitor.settings.pinned
        w.level = on ? .floating : .normal
        w.collectionBehavior = on ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.fullScreenPrimary]
        pinMenuItem?.state = on ? .on : .off
    }
    @objc func releaseControl() { control("release", nil) }
    @objc func setCountdown(_ i: NSMenuItem) { control("countdown", Double(i.tag)) }
    @objc func quit() { NSApp.terminate(nil) }

    func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let p = monitor.globalPhase
        let color: NSColor
        switch p {
        case .arming: color = .systemOrange
        case .control: color = .systemRed
        case .waiting: color = .systemPink
        case .operating, .browsing: color = .systemPurple
        case .chrome: color = .systemIndigo
        case .working, .observing: color = .systemYellow
        case .agents: color = .systemPurple
        case .thinking, .compacting: color = .systemCyan
        case .done: color = .systemGreen
        case .error: color = .systemRed
        case .idle, .ended: color = .secondaryLabelColor
        }
        let active = monitor.sessions.values.filter { ![.ended, .idle, .done].contains($0.effectivePhase) }.count
        let t = NSMutableAttributedString(string: "◆ ", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 13, weight: .black)])
        var label = p.title
        if p == .arming, let g = monitor.activeGate { label = "TAKING SCREEN \(Int(g.remaining.rounded(.up)))" }
        if p == .agents { label = monitor.globalTitle }
        if active > 1 { label += " ×\(active)" }
        t.append(NSAttributedString(string: label, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
                                                                .foregroundColor: (p == .control || p == .arming) ? color : NSColor.labelColor]))
        button.attributedTitle = t
    }

    func setupMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide AgentHUD", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit AgentHUD", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let winItem = NSMenuItem(); main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        winMenu.addItem(.separator())
        let pin = item("Always on Top", #selector(togglePinned), key: "t", on: monitor.settings.pinned)
        pin.keyEquivalentModifierMask = [.command, .shift]
        winMenu.addItem(pin)
        pinMenuItem = pin
        winItem.submenu = winMenu
        NSApp.mainMenu = main
    }

    // MARK: HUD window

    func showHUD() {
        if window == nil {
            let cfg = WKWebViewConfiguration()
            cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
            let web = WKWebView(frame: .zero, configuration: cfg)
            web.setValue(false, forKey: "drawsBackground")
            web.uiDelegate = self
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 940),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.backgroundColor = NSColor(red: 0.01, green: 0.03, blue: 0.05, alpha: 1)
            w.isReleasedWhenClosed = false
            // WKWebView swallows title-bar drags, so a native strip over the HUD's top bar moves the window.
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 1500, height: 940))
            web.frame = root.bounds
            web.autoresizingMask = [.width, .height]
            root.addSubview(web)
            let strip = DragStrip(frame: NSRect(x: 0, y: root.bounds.height - 64, width: root.bounds.width, height: 64))
            strip.autoresizingMask = [.width, .minYMargin]
            root.addSubview(strip)
            w.contentView = root
            w.minSize = NSSize(width: 1000, height: 640)
            w.setFrameAutosaveName("AgentHUDMain")
            if w.frame.origin == .zero { w.center() }
            web.load(URLRequest(url: URL(string: "http://127.0.0.1:\(PORT)/")!))
            window = w
            applyPinned()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

if let i = CommandLine.arguments.firstIndex(of: "--render-overlay"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    MainActor.assumeIsolated { OverlaySnapshot.run(CommandLine.arguments[i + 1]) }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-hud"), i + 1 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    // Optional size: --render-hud out.png <url> 1859x1000
    let size = (i + 3 < a.count ? a[i + 3] : "1680x1000").split(separator: "x").compactMap { Double($0) }
    MainActor.assumeIsolated {
        HUDSnapshot.run(a[i + 1], url: i + 2 < a.count ? a[i + 2] : "http://127.0.0.1:\(PORT)/",
                        width: size.count == 2 ? size[0] : 1680, height: size.count == 2 ? size[1] : 1000)
    }
    app.run()
}

if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
    let a = CommandLine.arguments
    let code = MainActor.assumeIsolated { SelfTest.run(dir: i + 1 < a.count ? a[i + 1] : FileManager.default.currentDirectoryPath) }
    exit(code)
}

/// `AgentHUD --where <App>`: which displays the app's windows are on (what the app heads-up would light).
if let i = CommandLine.arguments.firstIndex(of: "--where"), i + 1 < CommandLine.arguments.count {
    let app = CommandLine.arguments[i + 1]
    let found = AppDisplays.of(app: app, bundleIds: app == "Safari" ? ["com.apple.Safari"] : app == "Google Chrome" ? ChromeBar.bundleIds : [])
    for s in NSScreen.screens {
        let id = AppDisplays.id(of: s)
        print("display \(id) \"\(s.localizedName)\" \(Int(s.frame.width))x\(Int(s.frame.height)) at \(Int(s.frame.minX)),\(Int(s.frame.minY))"
              + (s == NSScreen.screens.first ? " (menu bar)" : "") + (found.contains(id) ? "  <- \(app) is here" : ""))
    }
    if found.isEmpty { print("\(app): no window found on any display (every display would light up)") }
    exit(0)
}

/// `AgentHUD --classify "<shell command>" [folder it runs in]`: what the screen guard makes of a command (no app started).
if let i = CommandLine.arguments.firstIndex(of: "--classify"), i + 1 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    let h = ToolKind.screen("Bash", input: ["command": a[i + 1]], cwd: i + 2 < a.count ? a[i + 2] : FileManager.default.currentDirectoryPath)
    print("kind: \(h.kind.rawValue)  app: \(h.app.isEmpty ? "-" : h.app)  script: \(h.script)  note: \(h.note.isEmpty ? "-" : h.note)")
    exit(0)
}

/// Transparent strip that drags the window (double-click zooms, like a title bar).
final class DragStrip: NSView {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: event) }
    }
    override var mouseDownCanMoveWindow: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

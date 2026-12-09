import AVFoundation
import Foundation

/// Spoken alerts. Uses the local Kokoro server (installed by scripts/install-voice.sh) and falls back
/// to the macOS British system voice when Kokoro isn't installed or is still starting.
/// Everything is local: no network, no tokens.
final class Voice: NSObject, AVAudioPlayerDelegate {
    enum Priority: Int { case low = 0, normal = 1, urgent = 2 }

    static let ttsPort = 47824
    static let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/agent-hud/tts")
    static let categories = ["screen", "needs", "done", "summary", "errors", "agents"]
    static let defaultCategories: [String: Bool] = ["screen": true, "needs": true, "done": true, "summary": false, "errors": true, "agents": false]

    private let d = UserDefaults.standard
    var enabled: Bool { get { d.object(forKey: "voice") as? Bool ?? true } set { d.set(newValue, forKey: "voice") } }
    var voiceName: String { get { d.string(forKey: "voiceName") ?? "bm_george" } set { d.set(newValue, forKey: "voiceName"); cache.removeAll(); prewarm() } }
    var speed: Double { get { d.object(forKey: "voiceSpeed") as? Double ?? 1.05 } set { d.set(newValue, forKey: "voiceSpeed"); cache.removeAll(); prewarm() } }
    var events: [String: Bool] {
        get { Self.defaultCategories.merging(d.dictionary(forKey: "voiceEvents") as? [String: Bool] ?? [:]) { $1 } }
        set { d.set(newValue, forKey: "voiceEvents") }
    }

    private(set) var engine = "system"          // kokoro | starting | system
    private(set) var voices: [String] = []
    private var process: Process?
    private var restarts = 0
    private var quitting = false
    private var cache: [String: Data] = [:]
    private var queue: [(text: String, prio: Priority)] = []
    private var player: AVAudioPlayer?
    private let synth = AVSpeechSynthesizer()
    private var speaking = false
    private var recent: [String: Date] = [:]
    private var pendingFetch: Set<String> = []
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()
    var onChange: (() -> Void)?

    /// Fixed lines rendered ahead of time so screen warnings play instantly.
    static func fixedPhrases(countdown: Double) -> [String] {
        ["Hands off. I'm taking the screen in \(Int(countdown)).", "Taking the screen again.", "You're using the mouse. I'll wait.",
         "Screen is yours.", "Understood. Standing down.", "I need access to your screen."]
    }
    var countdown: Double = 3

    // MARK: server lifecycle

    func start() {
        let py = Self.dir.appendingPathComponent("venv/bin/python")
        let script = Self.dir.appendingPathComponent("kokoro_server.py")
        guard FileManager.default.isExecutableFile(atPath: py.path),
              FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: Self.dir.appendingPathComponent("kokoro-v1.0.onnx").path) else {
            engine = "system"; onChange?(); return
        }
        engine = "starting"; onChange?()
        // An earlier AgentHUD may have left a server running: reuse it.
        health { [weak self] ok in
            guard let self else { return }
            if ok { self.ready() } else { self.launch(py, script) }
        }
    }

    private func launch(_ py: URL, _ script: URL) {
        let p = Process()
        p.executableURL = py
        p.arguments = [script.path]
        var env = ProcessInfo.processInfo.environment
        env["AGENTHUD_TTS_PORT"] = "\(Self.ttsPort)"
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.quitting else { return }
                self.engine = "system"; self.onChange?()
                if self.restarts < 3 { self.restarts += 1; DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.start() } }
            }
        }
        do { try p.run(); process = p } catch { engine = "system"; onChange?(); return }
        poll(tries: 60)
    }

    private func poll(tries: Int) {
        health { [weak self] ok in
            guard let self else { return }
            if ok { self.ready() }
            else if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.poll(tries: tries - 1) } }
            else { self.engine = "system"; self.onChange?() }
        }
    }

    private func ready() {
        engine = "kokoro"
        restarts = 0
        fetchVoices()
        prewarm()
        onChange?()
    }

    func stop() {
        quitting = true
        process?.terminate()
    }

    private func health(_ done: @escaping (Bool) -> Void) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.ttsPort)/")!)
        r.timeoutInterval = 1
        session.dataTask(with: r) { data, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200 && data.map { String(decoding: $0, as: UTF8.self) == "ok" } == true
            DispatchQueue.main.async { done(ok) }
        }.resume()
    }

    private func fetchVoices() {
        session.dataTask(with: URL(string: "http://127.0.0.1:\(Self.ttsPort)/voices")!) { [weak self] data, _, _ in
            let list = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] } ?? []
            DispatchQueue.main.async { self?.voices = list.filter { $0.hasPrefix("b") || $0.hasPrefix("a") }; self?.onChange?() }
        }.resume()
    }

    func prewarm() {
        guard engine == "kokoro" else { return }
        for t in Self.fixedPhrases(countdown: countdown) { render(t) { _ in } }
    }

    // MARK: speaking

    /// Queue a line. Urgent lines (screen control) cut off whatever is playing.
    func say(_ text: String, category: String, _ prio: Priority = .normal) {
        guard enabled, events[category] ?? false else { return }
        sayNow(text, prio)
    }

    func sayNow(_ text: String, _ prio: Priority = .normal) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if let last = recent[t], Date().timeIntervalSince(last) < 5 { return }
        recent[t] = Date()
        if prio == .urgent {
            queue.removeAll()
            player?.stop(); player = nil
            if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
            speaking = false
        }
        if queue.count >= 4 { queue.removeFirst() }
        queue.append((t, prio))
        queue.sort { $0.prio.rawValue > $1.prio.rawValue }
        pump()
    }

    private func pump() {
        guard !speaking, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        speaking = true
        if engine == "kokoro" {
            render(next.text) { [weak self] data in
                guard let self else { return }
                if let data, let p = try? AVAudioPlayer(data: data) {
                    p.delegate = self
                    self.player = p
                    p.play()
                } else {
                    self.system(next.text)
                }
            }
        } else {
            system(next.text)
        }
    }

    private func system(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-GB")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(min(1.3, max(0.8, speed)))
        synth.speak(u)
        // AVSpeechSynthesizer has its own queue; release ours after a rough duration.
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(text.count) * 0.065 + 0.4) { [weak self] in
            self?.speaking = false; self?.pump()
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        speaking = false
        pump()
    }

    private func render(_ text: String, _ done: @escaping (Data?) -> Void) {
        let key = "\(voiceName)|\(speed)|\(text)"
        if let d = cache[key] { done(d); return }
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.ttsPort)/tts")!)
        r.httpMethod = "POST"
        r.setValue("1", forHTTPHeaderField: "X-AgentHUD")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text, "voice": voiceName, "speed": speed])
        session.dataTask(with: r) { [weak self] data, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async {
                if ok, let data {
                    if (self?.cache.count ?? 0) > 200 { self?.cache.removeAll() }
                    self?.cache[key] = data
                    done(data)
                } else { done(nil) }
            }
        }.resume()
    }

    var snapshot: [String: Any] {
        ["on": enabled, "name": voiceName, "speed": speed, "events": events, "engine": engine, "voices": voices]
    }
}

/// "carbide-native" → "carbide native" so session names read naturally.
func spoken(_ name: String) -> String {
    name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "+", with: " ")
}

/// First sentence of Claude's last reply, short enough to speak.
func firstSentence(_ s: String, max: Int = 180) -> String {
    let flat = s.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
    var out = ""
    for ch in flat {
        out.append(ch)
        if ".!?".contains(ch), out.count > 20 { break }
        if out.count >= max { out += "…"; break }
    }
    return out
}

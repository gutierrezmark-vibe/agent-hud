import AppKit
import WebKit

/// `AgentHUD --render-hud <file.png> [url]` loads the running HUD page in an off-screen web view and writes a PNG of it.
/// It draws only its own page, so it needs no screen-recording access (unlike screencapture).
enum HUDSnapshot {
    @MainActor static var keep: [AnyObject] = []

    @MainActor static func run(_ out: String, url: String = "http://127.0.0.1:\(PORT)/", width: CGFloat = 1680, height: CGFloat = 1000) {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.setFrameOrigin(NSPoint(x: -20000, y: -20000))   // off every screen
        let cfg = WKWebViewConfiguration()
        // A local test page (file://) loads its scripts from its own folder.
        cfg.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        let web = WKWebView(frame: frame, configuration: cfg)
        win.contentView = web
        win.orderBack(nil)
        keep = [win, web]
        guard let u = URL(string: url) else { print("bad url"); exit(1) }
        if u.isFileURL { web.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent()) } else { web.load(URLRequest(url: u)) }
        // Give the page time to connect to /stream and draw a few frames.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            web.takeSnapshot(with: nil) { img, err in
                guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { print("render failed: \(err?.localizedDescription ?? "?")"); exit(1) }
                do { try png.write(to: URL(fileURLWithPath: out)); print(out) } catch { print("write failed: \(error)"); exit(1) }
                exit(0)
            }
        }
    }
}

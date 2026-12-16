import AppKit
import CoreGraphics

/// Which displays an app's windows are on, so the app heads-up (Safari, Chrome …) lights the display the person sees
/// that app on, not every display. Window positions and owners come from the window server: no Screen Recording or
/// Accessibility permission is needed for those (only window titles would need it, and they aren't read).
enum AppDisplays {
    /// Display ids showing a normal window of the app (by name, e.g. "Safari"; Safari and Chrome also by bundle id).
    /// Empty = not found (app not running, its windows on another Space or minimised): the caller then lights every display.
    static func of(app: String) -> Set<CGDirectDisplayID> {
        let bundleIds = app == "Safari" ? ["com.apple.Safari"] : app == "Google Chrome" ? ChromeBar.bundleIds : []
        let pids = Set(NSWorkspace.shared.runningApplications.filter { a in
            (!app.isEmpty && (a.localizedName == app || a.bundleURL?.deletingPathExtension().lastPathComponent == app))
                || bundleIds.contains(a.bundleIdentifier ?? "")
        }.map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        let displays = activeDisplays()
        var out = Set<CGDirectDisplayID>()
        for w in list {
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pids.contains(pid),
                  (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width >= 120, r.height >= 80 else { continue }
            // The display holding the window's centre (a window straddling two displays counts on the one it's mostly on).
            let c = CGPoint(x: r.midX, y: r.midY)
            if let d = displays.first(where: { CGDisplayBounds($0).contains(c) }) { out.insert(d) }
            else if let d = displays.max(by: { CGDisplayBounds($0).intersection(r).area < CGDisplayBounds($1).intersection(r).area }),
                    !CGDisplayBounds(d).intersection(r).isNull { out.insert(d) }
        }
        return out
    }

    static func activeDisplays() -> [CGDirectDisplayID] {
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &n) == .success, n > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        guard CGGetActiveDisplayList(n, &ids, &n) == .success else { return [] }
        return Array(ids.prefix(Int(n)))
    }

    static func id(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

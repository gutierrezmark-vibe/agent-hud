import AppKit
import SwiftUI

// MARK: - Shared view model

struct Toast: Identifiable, Equatable {
    let id: String
    let kind: String      // waiting | done | error
    let title: String
    let body: String
    let expires: Date?
}

final class OverlayModel: ObservableObject {
    @Published var gateActive = false
    @Published var gateRemaining: Double = 0
    @Published var gateFull: Double = 3
    @Published var gateBusy = false
    @Published var gateWaited: Double = 0
    @Published var gateLabel = ""
    @Published var gateDetail = ""
    @Published var gateSession = ""
    @Published var controlActive = false
    @Published var controlExecuting = false
    @Published var controlLabel = ""
    @Published var controlQuiet: Double = 0
    @Published var holdSeconds: Double = 20
    @Published var returnedAt: Date?
    @Published var chromeActive = false
    @Published var chromeArming = false
    @Published var chromeTitle = ""
    @Published var chromeExecuting = false
    @Published var chromeLabel = ""
    @Published var chromeSource = ""
    @Published var chromeReturnedAt: Date?
    @Published var appActive = false
    @Published var appArming = false
    @Published var appTitle = ""
    @Published var appExecuting = false
    @Published var appLabel = ""
    @Published var appSource = ""
    @Published var appReturnedAt: Date?
    @Published var appReturnedName = ""
    /// Displays showing the app / Chrome in use (empty = not found: every display).
    @Published var appDisplays: Set<CGDirectDisplayID> = []
    @Published var chromeDisplays: Set<CGDirectDisplayID> = []
    @Published var toasts: [Toast] = []
    @Published var edgeGlow = true
}

enum HUDColor {
    static let cyan = Color(red: 0.30, green: 0.91, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.70, blue: 0.18)
    static let red = Color(red: 1.0, green: 0.22, blue: 0.20)
    static let magenta = Color(red: 1.0, green: 0.30, blue: 0.85)
    static let green = Color(red: 0.30, green: 1.0, blue: 0.62)
    static let violet = Color(red: 0.62, green: 0.45, blue: 1.0)
    static let ink = Color(red: 0.02, green: 0.05, blue: 0.08)
}

// MARK: - Full-screen click-through layer

struct OverlayRootView: View {
    @ObservedObject var m: OverlayModel
    let showsBanners: Bool   // only the main screen carries pills and toasts (the app and Chrome pills follow their app)
    var displayID: CGDirectDisplayID = 0

    /// The app or Chrome heads-up belongs on this display: one of its windows is here (or nobody knows where it is).
    func here(_ displays: Set<CGDirectDisplayID>) -> Bool { displays.isEmpty ? true : displays.contains(displayID) }
    /// Its pill: on the displays showing the app, else the main one.
    func pillHere(_ displays: Set<CGDirectDisplayID>) -> Bool { displays.isEmpty ? showsBanners : displays.contains(displayID) }

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            ZStack {
                if m.edgeGlow { edge(t) }
                VStack(spacing: 0) {
                    let control = showsBanners && m.controlActive && !m.gateActive
                    let chrome = pillHere(m.chromeDisplays) && m.chromeActive && !m.gateActive
                    if control { controlPill(t) }
                    if showsBanners, let r = m.returnedAt, Date().timeIntervalSince(r) < 2.4 { returnedPill(r) }
                    if chrome { chromePill(t).padding(.top, control ? 8 : 0) }
                    else if pillHere(m.chromeDisplays), let r = m.chromeReturnedAt, Date().timeIntervalSince(r) < 2.4 { chromeReturnedPill(r) }
                    if pillHere(m.appDisplays) && m.appActive && !m.gateActive { appPill(t).padding(.top, control || chrome ? 8 : 0) }
                    else if pillHere(m.appDisplays), let r = m.appReturnedAt, Date().timeIntervalSince(r) < 2.4 { appReturnedPill(r) }
                    Spacer()
                }
                .padding(.top, 34)
                if showsBanners {
                    VStack(alignment: .trailing, spacing: 10) {
                        ForEach(m.toasts) { toastView($0, t) }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 40).padding(.trailing, 18)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder func edge(_ t: Double) -> some View {
        if m.gateActive {
            let p = 0.5 + 0.5 * sin(t * (m.gateBusy ? 14 : 8))
            glow(m.gateBusy ? HUDColor.red : HUDColor.amber, intensity: 0.55 + 0.45 * p, width: 10)
        } else if m.controlActive {
            let p = 0.5 + 0.5 * sin(t * (m.controlExecuting ? 6 : 2.4))
            glow(HUDColor.red, intensity: m.controlExecuting ? 0.7 + 0.3 * p : 0.32 + 0.25 * p, width: m.controlExecuting ? 8 : 5)
        } else if m.chromeActive && here(m.chromeDisplays) {
            let p = 0.5 + 0.5 * sin(t * (m.chromeArming ? 10 : m.chromeExecuting ? 4 : 2))
            glow(m.chromeArming ? HUDColor.amber : HUDColor.violet, intensity: m.chromeArming ? 0.6 + 0.4 * p : 0.28 + 0.22 * p, width: m.chromeArming ? 8 : 4)
        } else if m.appActive && here(m.appDisplays) {
            let p = 0.5 + 0.5 * sin(t * (m.appArming ? 10 : m.appExecuting ? 4 : 2))
            glow(m.appArming ? HUDColor.amber : HUDColor.cyan, intensity: m.appArming ? 0.6 + 0.4 * p : 0.3 + 0.22 * p, width: m.appArming ? 8 : 4)
        } else if let r = m.returnedAt {
            let a = Date().timeIntervalSince(r)
            if a < 1.6 { glow(HUDColor.green, intensity: max(0, 1 - a / 1.6), width: 9) }
        }
    }

    func glow(_ c: Color, intensity: Double, width: CGFloat) -> some View {
        ZStack {
            Rectangle().strokeBorder(c.opacity(0.55 * intensity), lineWidth: width * 4).blur(radius: 28)
            Rectangle().strokeBorder(c.opacity(0.85 * intensity), lineWidth: width).blur(radius: 6)
            Rectangle().strokeBorder(c.opacity(intensity), lineWidth: 2)
            Brackets().stroke(c.opacity(intensity), style: StrokeStyle(lineWidth: 4, lineCap: .square))
                .padding(14)
        }
    }

    func controlPill(_ t: Double) -> some View {
        let left = max(0, m.holdSeconds - m.controlQuiet)
        return HStack(spacing: 10) {
            Circle().fill(HUDColor.red).frame(width: 10, height: 10)
                .opacity(m.controlExecuting ? 0.5 + 0.5 * sin(t * 10) : 1)
                .shadow(color: HUDColor.red, radius: 6)
            Text(m.controlExecuting ? "CLAUDE HAS THE SCREEN" : "CLAUDE HOLDING SCREEN")
                .font(.system(size: 13, weight: .heavy, design: .monospaced)).tracking(2)
            Text(m.controlExecuting ? m.controlLabel : "hands off · \(Int(left.rounded(.up)))s")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.7))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(HUDPlate(color: HUDColor.red))
    }

    func chromePill(_ t: Double) -> some View {
        let c = m.chromeArming ? HUDColor.amber : HUDColor.violet
        return HStack(spacing: 10) {
            Image(systemName: "globe").font(.system(size: 14, weight: .bold)).foregroundStyle(c)
                .opacity(m.chromeExecuting || m.chromeArming ? 0.75 + 0.25 * sin(t * 8) : 1)
                .shadow(color: c, radius: 6)
            Text(m.chromeTitle.isEmpty ? (m.chromeArming ? "CLAUDE IS ABOUT TO USE CHROME" : "CLAUDE IS USING CHROME") : m.chromeTitle)
                .font(.system(size: 13, weight: .heavy, design: .monospaced)).tracking(2)
            Text([m.chromeSource, m.chromeLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(HUDPlate(color: c))
        .frame(maxWidth: 760)
    }

    func appPill(_ t: Double) -> some View {
        let c = m.appArming ? HUDColor.amber : HUDColor.cyan
        return HStack(spacing: 10) {
            Image(systemName: "macwindow").font(.system(size: 14, weight: .bold)).foregroundStyle(c)
                .opacity(m.appExecuting || m.appArming ? 0.75 + 0.25 * sin(t * 8) : 1)
                .shadow(color: c, radius: 6)
            Text(m.appTitle).font(.system(size: 13, weight: .heavy, design: .monospaced)).tracking(2)
            Text((["hands off"] + [m.appSource, m.appLabel].filter { !$0.isEmpty }).joined(separator: " · "))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(HUDPlate(color: c))
        .frame(maxWidth: 760)
    }

    func appReturnedPill(_ r: Date) -> some View {
        let a = Date().timeIntervalSince(r)
        return HStack(spacing: 10) {
            Image(systemName: "macwindow")
            Text("\(m.appReturnedName.isEmpty ? "YOUR APP" : m.appReturnedName.uppercased()) IS YOURS")
                .font(.system(size: 13, weight: .heavy, design: .monospaced)).tracking(2)
        }
        .foregroundStyle(HUDColor.green)
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(HUDPlate(color: HUDColor.green))
        .opacity(a < 1.8 ? 1 : max(0, 1 - (a - 1.8) / 0.6))
    }

    func chromeReturnedPill(_ r: Date) -> some View {
        let a = Date().timeIntervalSince(r)
        return HStack(spacing: 10) {
            Image(systemName: "globe")
            Text("CHROME IS YOURS").font(.system(size: 13, weight: .heavy, design: .monospaced)).tracking(2)
        }
        .foregroundStyle(HUDColor.green)
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(HUDPlate(color: HUDColor.green))
        .opacity(a < 1.8 ? 1 : max(0, 1 - (a - 1.8) / 0.6))
    }

    func returnedPill(_ r: Date) -> some View {
        let a = Date().timeIntervalSince(r)
        return HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
            Text("SCREEN IS YOURS").font(.system(size: 13, weight: .heavy, design: .monospaced)).tracking(2)
        }
        .foregroundStyle(HUDColor.green)
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(HUDPlate(color: HUDColor.green))
        .opacity(a < 1.8 ? 1 : max(0, 1 - (a - 1.8) / 0.6))
    }

    func toastView(_ toast: Toast, _ t: Double) -> some View {
        let c = toast.kind == "waiting" ? HUDColor.magenta : toast.kind == "error" ? HUDColor.red : HUDColor.green
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().stroke(c.opacity(0.4), lineWidth: 2).frame(width: 30, height: 30)
                Circle().trim(from: 0, to: 0.3).stroke(c, lineWidth: 2).frame(width: 30, height: 30)
                    .rotationEffect(.degrees(t * 160))
                Image(systemName: toast.kind == "waiting" ? "person.wave.2.fill" : toast.kind == "error" ? "exclamationmark.triangle.fill" : "checkmark")
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(c)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(toast.title).font(.system(size: 12, weight: .heavy, design: .monospaced)).tracking(1.5).foregroundStyle(c)
                Text(toast.body).font(.system(size: 12, weight: .regular)).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(3).frame(maxWidth: 300, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 360, alignment: .leading)
        .background(HUDPlate(color: c))
    }
}

struct Brackets: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let l: CGFloat = 46
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0), (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
            p.move(to: CGPoint(x: x, y: y + dy * l)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x + dx * l, y: y))
        }
        return p
    }
}

struct HUDPlate: View {
    let color: Color
    var body: some View {
        ZStack {
            CutCorner(cut: 10).fill(HUDColor.ink.opacity(0.86))
            CutCorner(cut: 10).stroke(color.opacity(0.9), lineWidth: 1.2)
            CutCorner(cut: 10).stroke(color.opacity(0.5), lineWidth: 5).blur(radius: 8)
        }
    }
}

struct CutCorner: Shape {
    let cut: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + cut, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cut))
        p.addLine(to: CGPoint(x: r.maxX - cut, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + cut))
        p.closeSubpath()
        return p
    }
}

// MARK: - Gate panel (clickable)

struct GatePanelView: View {
    @ObservedObject var m: OverlayModel
    var onGo: () -> Void
    var onBlock: () -> Void

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let c = m.gateBusy ? HUDColor.red : HUDColor.amber
            HStack(spacing: 22) {
                ZStack {
                    ForEach(0..<3) { i in
                        Circle().trim(from: 0, to: 0.18).stroke(c.opacity(0.55), lineWidth: 2)
                            .frame(width: 112 - CGFloat(i) * 6, height: 112 - CGFloat(i) * 6)
                            .rotationEffect(.degrees(t * (i % 2 == 0 ? 120 : -90) + Double(i) * 120))
                    }
                    Circle().stroke(c.opacity(0.2), lineWidth: 6).frame(width: 90, height: 90)
                    Circle().trim(from: 0, to: max(0, m.gateRemaining / max(m.gateFull, 0.1)))
                        .stroke(c, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90)).frame(width: 90, height: 90)
                        .shadow(color: c, radius: 8)
                    if m.gateBusy {
                        Image(systemName: "hand.raised.fill").font(.system(size: 30, weight: .bold)).foregroundStyle(c)
                    } else {
                        Text("\(Int(m.gateRemaining.rounded(.up)))")
                            .font(.system(size: 40, weight: .heavy, design: .monospaced)).foregroundStyle(c)
                            .shadow(color: c, radius: 10)
                    }
                }
                .frame(width: 116, height: 116)

                VStack(alignment: .leading, spacing: 7) {
                    Text("⚠ CLAUDE IS ABOUT TO TAKE THE SCREEN")
                        .font(.system(size: 14, weight: .heavy, design: .monospaced)).tracking(1.5).foregroundStyle(c)
                    Text(m.gateBusy ? "You're using the mouse/keyboard — Claude is waiting for you to let go."
                                    : "Hands off the mouse & keyboard. Control passes in \(Int(m.gateRemaining.rounded(.up)))s.")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text("\(m.gateSession) · \(m.gateLabel)\(m.gateDetail.isEmpty ? "" : " · " + m.gateDetail)")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    HStack(spacing: 10) {
                        Button(action: onGo) {
                            Text("GO NOW").font(.system(size: 12, weight: .heavy, design: .monospaced)).tracking(1.5)
                                .padding(.horizontal, 16).padding(.vertical, 7)
                                .background(CutCorner(cut: 6).fill(HUDColor.cyan.opacity(0.18)))
                                .overlay(CutCorner(cut: 6).stroke(HUDColor.cyan, lineWidth: 1))
                                .foregroundStyle(HUDColor.cyan)
                        }.buttonStyle(.plain)
                        Button(action: onBlock) {
                            Text("BLOCK").font(.system(size: 12, weight: .heavy, design: .monospaced)).tracking(1.5)
                                .padding(.horizontal, 16).padding(.vertical, 7)
                                .background(CutCorner(cut: 6).fill(HUDColor.red.opacity(0.18)))
                                .overlay(CutCorner(cut: 6).stroke(HUDColor.red, lineWidth: 1))
                                .foregroundStyle(HUDColor.red)
                        }.buttonStyle(.plain)
                        Spacer()
                        Text("auto-block in \(max(0, 30 - Int(m.gateWaited)))s")
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.4))
                            .opacity(m.gateBusy ? 1 : 0)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 16)
            .frame(width: 640, height: 160)
            .background(HUDPlate(color: c))
        }
    }
}

// MARK: - Window management

final class OverlayController {
    let model = OverlayModel()
    private var windows: [NSWindow] = []
    private var gatePanel: NSPanel?
    var onGo: (() -> Void)?
    var onBlock: (() -> Void)?
    private var visible = false

    init() {
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebuild()
        }
    }

    private func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.enumerated().map { idx, screen in
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.level = .screenSaver
            w.ignoresMouseEvents = true
            w.sharingType = .none            // keep it out of Claude's screenshots where macOS allows
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.contentView = NSHostingView(rootView: OverlayRootView(m: model, showsBanners: screen == NSScreen.main || (NSScreen.main == nil && idx == 0),
                                                                displayID: AppDisplays.id(of: screen)))
            w.setFrame(screen.frame, display: false)
            return w
        }
        visible = false
        update(force: true)
    }

    private var needsLayer: Bool {
        model.gateActive || model.controlActive || model.chromeActive || model.appActive || !model.toasts.isEmpty
            || (model.returnedAt.map { Date().timeIntervalSince($0) < 2.6 } ?? false)
            || (model.chromeReturnedAt.map { Date().timeIntervalSince($0) < 2.6 } ?? false)
            || (model.appReturnedAt.map { Date().timeIntervalSince($0) < 2.6 } ?? false)
    }

    func update(force: Bool = false) {
        let want = needsLayer
        if want != visible || force {
            visible = want
            windows.forEach { want ? $0.orderFrontRegardless() : $0.orderOut(nil) }
        }
        if model.gateActive { showGate() } else { gatePanel?.orderOut(nil) }
    }

    private func showGate() {
        if gatePanel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 160),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.becomesKeyOnlyIfNeeded = true
            p.hidesOnDeactivate = false
            p.sharingType = .none
            p.contentView = NSHostingView(rootView: GatePanelView(m: model, onGo: { [weak self] in self?.onGo?() },
                                                                    onBlock: { [weak self] in self?.onBlock?() }))
            gatePanel = p
        }
        guard let p = gatePanel, let screen = NSScreen.main else { return }
        let f = screen.visibleFrame
        p.setFrameOrigin(NSPoint(x: f.midX - 320, y: f.maxY - 160 - 24))
        if !p.isVisible { p.orderFrontRegardless() }
    }
}

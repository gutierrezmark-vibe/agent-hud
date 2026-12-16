import AppKit
import SwiftUI

/// `AgentHUD --render-overlay <dir>` writes PNGs of each overlay state without touching the screen.
enum OverlaySnapshot {
    @MainActor static func run(_ dir: String) {
        let size = CGSize(width: 1440, height: 900)
        @MainActor func write<V: View>(_ v: V, _ name: String) {
            let r = ImageRenderer(content: v.frame(width: size.width, height: size.height).background(Color(white: 0.16)))
            r.scale = 1
            guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { print("render failed \(name)"); return }
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        let m = OverlayModel()
        m.gateActive = true; m.gateRemaining = 2.4; m.gateFull = 3; m.gateLabel = "computer·computer_batch"
        m.gateDetail = "3 actions: left_click, type, key"; m.gateSession = "stepboard"
        write(ZStack(alignment: .top) { OverlayRootView(m: m, showsBanners: true); GatePanelView(m: m, onGo: {}, onBlock: {}).padding(.top, 40) }, "1-arming")
        let b = OverlayModel()
        b.gateActive = true; b.gateBusy = true; b.gateRemaining = 3; b.gateFull = 3; b.gateWaited = 6
        b.gateLabel = "computer·left_click"; b.gateDetail = "@900,610"; b.gateSession = "stepboard"
        write(ZStack(alignment: .top) { OverlayRootView(m: b, showsBanners: true); GatePanelView(m: b, onGo: {}, onBlock: {}).padding(.top, 40) }, "2-busy")
        let c = OverlayModel()
        c.controlActive = true; c.controlExecuting = true; c.controlLabel = "3 actions: left_click, type, key"
        c.toasts = [Toast(id: "a", kind: "waiting", title: "CLAUDE NEEDS YOU · STEPBOARD", body: "Approve Bash · git push", expires: nil)]
        write(OverlayRootView(m: c, showsBanners: true), "3-control")
        let d = OverlayModel()
        d.returnedAt = Date()
        d.toasts = [Toast(id: "b", kind: "done", title: "TASK COMPLETE · STEPBOARD", body: "Exported board.svg at 96 px/in and confirmed the outline in Fusion.", expires: nil)]
        write(OverlayRootView(m: d, showsBanners: true), "4-returned")
        let e = OverlayModel()
        e.chromeActive = true; e.chromeArming = true; e.chromeLabel = "Opens the Filters menu"; e.chromeSource = "ebay-auction"
        write(OverlayRootView(m: e, showsBanners: true), "5-chrome-arming")
        let f = OverlayModel()
        f.chromeActive = true; f.chromeExecuting = true; f.chromeLabel = "driving your browser"; f.chromeSource = "side panel"
        write(OverlayRootView(m: f, showsBanners: true), "6-chrome")
        let g = OverlayModel()
        g.appActive = true; g.appExecuting = true; g.appTitle = "CLAUDE IS USING AUTODESK FUSION"; g.appLabel = "Fusion script"; g.appSource = "stepboard"
        write(OverlayRootView(m: g, showsBanners: true), "7-app")
        let h = OverlayModel()
        h.returnedAt = Date(); h.chromeReturnedAt = Date(); h.appReturnedAt = Date(); h.appReturnedName = "Autodesk Fusion"
        write(OverlayRootView(m: h, showsBanners: true), "8-all-returned")
    }
}

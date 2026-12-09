// Renders the AgentHUD app icon (a glowing reactor) to a 1024px PNG.
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let rect = CGRect(x: 0, y: 0, width: size, height: size)
let bg = CGPath(roundedRect: rect.insetBy(dx: 100, dy: 100), cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.addPath(bg); ctx.clip()
let grad = CGGradient(colorsSpace: nil, colors: [NSColor(red: 0.03, green: 0.13, blue: 0.19, alpha: 1).cgColor,
                                                  NSColor(red: 0.0, green: 0.02, blue: 0.04, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(grad, startCenter: CGPoint(x: 512, y: 512), startRadius: 0, endCenter: CGPoint(x: 512, y: 512), endRadius: 520, options: [])
let cyan = NSColor(red: 0.30, green: 0.91, blue: 1.0, alpha: 1)
let c = CGPoint(x: 512, y: 512)
func arc(_ r: CGFloat, _ w: CGFloat, _ segs: Int, _ gap: CGFloat, _ alpha: CGFloat, _ rot: CGFloat = 0) {
    ctx.setStrokeColor(cyan.withAlphaComponent(alpha).cgColor)
    ctx.setLineWidth(w)
    ctx.setShadow(offset: .zero, blur: 30, color: cyan.cgColor)
    let step = CGFloat.pi * 2 / CGFloat(segs)
    for i in 0..<segs {
        let a0 = CGFloat(i) * step + rot
        ctx.addArc(center: c, radius: r, startAngle: a0, endAngle: a0 + step * (1 - gap), clockwise: false)
        ctx.strokePath()
    }
}
arc(330, 10, 90, 0.5, 0.45)
arc(290, 26, 3, 0.2, 0.95, 0.4)
arc(240, 8, 40, 0.4, 0.7)
arc(200, 18, 6, 0.3, 0.8, 0.2)
let core = CGGradient(colorsSpace: nil, colors: [NSColor.white.cgColor, cyan.cgColor, cyan.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 0.35, 1])!
ctx.setShadow(offset: .zero, blur: 0, color: nil)
ctx.drawRadialGradient(core, startCenter: c, startRadius: 0, endCenter: c, endRadius: 150, options: [])
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

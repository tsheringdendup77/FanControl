// Renders the FanControl app icon to a 1024x1024 PNG.
// Usage: swift Icon/make_icon.swift <out.png>
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let cs = CGColorSpaceCreateDeviceRGB()
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(red: r/255, green: g/255, blue: b/255, alpha: a) }

// macOS icon grid: 824pt body inset in 1024 canvas, corner ~185.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(bodyPath); ctx.setFillColor(rgb(24, 110, 225)); ctx.fillPath()
ctx.restoreGState()

// Background gradient
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [rgb(38, 214, 255), rgb(22, 118, 235), rgb(28, 42, 140)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 250, y: 924), end: CGPoint(x: 780, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
// Soft top highlight
let hl = CGGradient(colorsSpace: cs, colors: [rgb(255, 255, 255, 0.28), rgb(255, 255, 255, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(hl, startCenter: CGPoint(x: 400, y: 900), startRadius: 0, endCenter: CGPoint(x: 400, y: 900), endRadius: 600, options: [])
ctx.restoreGState()

let c = CGPoint(x: 512, y: 512)

// Housing ring
ctx.setStrokeColor(rgb(255, 255, 255, 0.22)); ctx.setLineWidth(26)
ctx.strokeEllipse(in: CGRect(x: c.x - 330, y: c.y - 330, width: 660, height: 660))
// Airflow arcs
ctx.setLineCap(.round); ctx.setLineWidth(14)
for (i, a) in [CGFloat(0.35), 2.45, 4.55].enumerated() {
    ctx.setStrokeColor(rgb(255, 255, 255, 0.55 - CGFloat(i) * 0.08))
    ctx.addArc(center: c, radius: 380, startAngle: a, endAngle: a + 0.9, clockwise: false)
    ctx.strokePath()
}

// Fan blades
func blade() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 0, y: 60))
    p.addCurve(to: CGPoint(x: 120, y: 290), control1: CGPoint(x: -40, y: 160), control2: CGPoint(x: 10, y: 280))
    p.addCurve(to: CGPoint(x: 245, y: 150), control1: CGPoint(x: 210, y: 300), control2: CGPoint(x: 260, y: 220))
    p.addCurve(to: CGPoint(x: 55, y: 30), control1: CGPoint(x: 200, y: 110), control2: CGPoint(x: 110, y: 80))
    p.closeSubpath()
    return p
}
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0, 20, 70, 0.45))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
for i in 0..<5 {
    var t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: CGFloat(i) * 2 * .pi / 5 + 0.2).scaledBy(x: 0.86, y: 0.86)
    if let path = blade().copy(using: &t) {
        ctx.addPath(path)
    }
}
ctx.setFillColor(rgb(255, 255, 255)); ctx.fillPath()
// Hub
ctx.setFillColor(rgb(255, 255, 255))
ctx.fillEllipse(in: CGRect(x: c.x - 82, y: c.y - 82, width: 164, height: 164))
ctx.endTransparencyLayer()
ctx.restoreGState()
// Hub detail
let hub = CGGradient(colorsSpace: cs, colors: [rgb(40, 150, 245), rgb(25, 60, 160)] as CFArray, locations: [0, 1])!
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: c.x - 52, y: c.y - 52, width: 104, height: 104)); ctx.clip()
ctx.drawLinearGradient(hub, start: CGPoint(x: c.x - 52, y: c.y + 52), end: CGPoint(x: c.x + 52, y: c.y - 52), options: [])
ctx.restoreGState()
ctx.setFillColor(rgb(255, 255, 255, 0.9))
ctx.fillEllipse(in: CGRect(x: c.x - 16, y: c.y - 16, width: 32, height: 32))

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")

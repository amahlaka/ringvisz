import AppKit
import CoreImage

// desktop <ring.png> <out.png>
// A 2880×1800 (1440×900 pt @2x) Mac desktop: generated wallpaper, menu bar with the RingVisz icon, a generic
// document window, and the ring floating over it. Nothing comes from the real desktop.
let args = CommandLine.arguments
let ring = NSImage(contentsOfFile: args[1])!
let W = 2880, H = 1800
let scale: CGFloat = 2
func pt(_ v: CGFloat) -> CGFloat { v * scale }
/// Rect given in points from the top-left, converted to bottom-left pixels.
func top(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: pt(x), y: CGFloat(H) - pt(y + h), width: pt(w), height: pt(h))
}

// MARK: Wallpaper: soft color fields, blurred.
func wallpaper() -> CGImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W / 4, pixelsHigh: H / 4, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let r = NSRect(x: 0, y: 0, width: W / 4, height: H / 4)
    NSGradient(colors: [NSColor(srgbRed: 0.10, green: 0.12, blue: 0.35, alpha: 1),
                        NSColor(srgbRed: 0.30, green: 0.10, blue: 0.40, alpha: 1)])!.draw(in: r, angle: -30)
    let blobs: [(CGFloat, CGFloat, CGFloat, NSColor)] = [
        (0.15, 0.80, 0.45, NSColor(srgbRed: 0.95, green: 0.45, blue: 0.40, alpha: 0.85)),
        (0.55, 0.95, 0.35, NSColor(srgbRed: 1.00, green: 0.70, blue: 0.35, alpha: 0.65)),
        (0.85, 0.55, 0.50, NSColor(srgbRed: 0.35, green: 0.30, blue: 0.95, alpha: 0.80)),
        (0.35, 0.25, 0.55, NSColor(srgbRed: 0.55, green: 0.20, blue: 0.70, alpha: 0.80)),
        (0.75, 0.10, 0.40, NSColor(srgbRed: 0.15, green: 0.55, blue: 0.85, alpha: 0.60)),
    ]
    for (x, y, rad, c) in blobs {
        let rr = rad * r.width
        c.setFill()
        NSBezierPath(ovalIn: NSRect(x: x * r.width - rr, y: y * r.height - rr * 0.7, width: rr * 2, height: rr * 1.4)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    let ci = CIImage(cgImage: rep.cgImage!)
    let blurred = ci.clampedToExtent().applyingGaussianBlur(sigma: 60).cropped(to: ci.extent)
        .transformed(by: CGAffineTransform(scaleX: 4, y: 4))
    return CIContext().createCGImage(blurred, from: CGRect(x: 0, y: 0, width: W, height: H))!
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.draw(wallpaper(), in: CGRect(x: 0, y: 0, width: W, height: H))

// MARK: Document window
let win = top(90, 120, 820, 600)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -pt(12)), blur: pt(40), color: NSColor(white: 0, alpha: 0.45).cgColor)
NSColor(white: 0.985, alpha: 1).setFill()
NSBezierPath(roundedRect: win, xRadius: pt(12), yRadius: pt(12)).fill()
ctx.restoreGState()
NSColor(white: 0, alpha: 0.12).setStroke()
let border = NSBezierPath(roundedRect: win.insetBy(dx: 0.5, dy: 0.5), xRadius: pt(12), yRadius: pt(12))
border.lineWidth = 1; border.stroke()
// Title bar
let titleH = pt(52)
NSGraphicsContext.saveGraphicsState()
NSBezierPath(roundedRect: win, xRadius: pt(12), yRadius: pt(12)).addClip()
NSColor(white: 0.94, alpha: 1).setFill()
NSRect(x: win.minX, y: win.maxY - titleH, width: win.width, height: titleH).fill()
NSColor(white: 0, alpha: 0.08).setFill()
NSRect(x: win.minX, y: win.maxY - titleH, width: win.width, height: 1).fill()
NSGraphicsContext.restoreGraphicsState()
for (i, c) in [NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1), NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
               NSColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: 1)].enumerated() {
    c.setFill()
    NSBezierPath(ovalIn: NSRect(x: win.minX + pt(20 + CGFloat(i) * 20), y: win.maxY - titleH / 2 - pt(6), width: pt(12), height: pt(12))).fill()
}
let para = NSMutableParagraphStyle(); para.alignment = .center
NSAttributedString(string: "Trip Notes", attributes: [.font: NSFont.systemFont(ofSize: pt(13), weight: .semibold),
    .foregroundColor: NSColor(white: 0.2, alpha: 1), .paragraphStyle: para])
    .draw(in: NSRect(x: win.minX, y: win.maxY - titleH / 2 - pt(9), width: win.width, height: pt(18)))
// Body text
let body = """
Lisbon, day three

Morning walk up to the castle, then pastéis de nata at the little place by the tram stop. \
The light here in the afternoon is unreal: everything turns gold around five.

To do
• Book the train to Sintra for Thursday
• Find the record shop Marta mentioned
• Sunset at the Miradouro de Santa Luzia

Packing for the coast: swimsuit, the good sunglasses, charger, the paperback I keep not finishing.
"""
let bodyPara = NSMutableParagraphStyle(); bodyPara.lineSpacing = pt(5); bodyPara.paragraphSpacing = pt(6)
let text = NSMutableAttributedString(string: body, attributes: [.font: NSFont.systemFont(ofSize: pt(15)),
    .foregroundColor: NSColor(white: 0.18, alpha: 1), .paragraphStyle: bodyPara])
text.addAttribute(.font, value: NSFont.systemFont(ofSize: pt(22), weight: .bold), range: NSRange(location: 0, length: 17))
text.addAttribute(.font, value: NSFont.systemFont(ofSize: pt(17), weight: .semibold), range: (body as NSString).range(of: "To do"))
text.draw(in: NSRect(x: win.minX + pt(40), y: win.minY + pt(30), width: pt(560), height: win.height - titleH - pt(60)))

// MARK: Ring, floating over the window's right edge
let ringSide = pt(500)
ring.draw(in: NSRect(x: pt(800), y: pt(60), width: ringSide, height: ringSide), from: .zero, operation: .sourceOver, fraction: 1)

// MARK: Menu bar (drawn last so it sits on top)
let barH = pt(24)
let bar = NSRect(x: 0, y: CGFloat(H) - barH, width: CGFloat(W), height: barH)
NSColor(white: 1, alpha: 0.22).setFill(); bar.fill()
func barText(_ s: String, _ x: CGFloat, bold: Bool = false) -> CGFloat {
    let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: pt(13), weight: bold ? .bold : .regular),
                                                       .foregroundColor: NSColor.white])
    a.draw(at: NSPoint(x: x, y: bar.minY + (barH - a.size().height) / 2))
    return a.size().width
}
func symbol(_ name: String, _ x: CGFloat, size: CGFloat = 14) -> CGFloat {
    let cfg = NSImage.SymbolConfiguration(pointSize: pt(size), weight: .medium).applying(.init(paletteColors: [.white]))
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return 0 }
    img.draw(at: NSPoint(x: x, y: bar.minY + (barH - img.size.height) / 2), from: .zero, operation: .sourceOver, fraction: 1)
    return img.size.width
}
var x = pt(18)
x += symbol("apple.logo", x, size: 15) + pt(20)
x += barText("Notes", x, bold: true) + pt(20)
for item in ["File", "Edit", "Format", "View", "Window", "Help"] { x += barText(item, x) + pt(20) }
// Right side, laid out from the right edge.
var rx = CGFloat(W) - pt(16)
let clock = NSAttributedString(string: "Sat 6 Dec  9:41", attributes: [.font: NSFont.systemFont(ofSize: pt(13)), .foregroundColor: NSColor.white])
rx -= clock.size().width; _ = barText("Sat 6 Dec  9:41", rx)
for name in ["switch.2", "wifi", "battery.100percent"] {
    let cfg = NSImage.SymbolConfiguration(pointSize: pt(14), weight: .medium)
    let w = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)?.size.width ?? 0
    rx -= w + pt(18); _ = symbol(name, rx)
}
// RingVisz status item, highlighted as if just used.
let cfg = NSImage.SymbolConfiguration(pointSize: pt(14), weight: .medium)
let iw = NSImage(systemSymbolName: "circle.dashed", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)?.size.width ?? 0
rx -= iw + pt(22)
NSColor(white: 1, alpha: 0.25).setFill()
NSBezierPath(roundedRect: NSRect(x: rx - pt(7), y: bar.minY + pt(2), width: iw + pt(14), height: barH - pt(4)), xRadius: pt(5), yRadius: pt(5)).fill()
_ = symbol("circle.dashed", rx)

NSGraphicsContext.restoreGraphicsState()
let flat = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
flat.draw(rep.cgImage!, in: CGRect(x: 0, y: 0, width: W, height: H))
try! NSBitmapImageRep(cgImage: flat.makeImage()!).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: args[2]))

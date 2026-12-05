import AppKit
// compose <ring.png> <out.png> <title> <subtitle> <hueA> <hueB>
let a = CommandLine.arguments
let ring = NSImage(contentsOfFile: a[1])!
let W = 2880, H = 1800
let hueA = CGFloat(Double(a[5])!), hueB = CGFloat(Double(a[6])!)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: W, height: H)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
// Background: deep gradient + two soft color glows.
NSGradient(colors: [NSColor(hue: hueA, saturation: 0.55, brightness: 0.16, alpha: 1),
                    NSColor(hue: hueB, saturation: 0.6, brightness: 0.05, alpha: 1)])!
    .draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -60)
func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ hue: CGFloat, _ alpha: CGFloat) {
    let g = NSGradient(colors: [NSColor(hue: hue, saturation: 0.8, brightness: 0.7, alpha: alpha), .clear])!
    g.draw(fromCenter: NSPoint(x: x, y: y), radius: 0, toCenter: NSPoint(x: x, y: y), radius: r, options: [])
}
glow(500, 1500, 1100, hueA, 0.28)
glow(2500, 250, 1200, hueB, 0.22)
// Ring, centered in the lower part.
let side: CGFloat = 1400
let ringRect = NSRect(x: (CGFloat(W) - side) / 2, y: 40, width: side, height: side)
ring.draw(in: ringRect, from: .zero, operation: .sourceOver, fraction: 1)
// Caption.
let para = NSMutableParagraphStyle(); para.alignment = .center
let title = NSAttributedString(string: a[3], attributes: [
    .font: NSFont.systemFont(ofSize: 104, weight: .bold), .foregroundColor: NSColor.white, .paragraphStyle: para])
let sub = NSAttributedString(string: a[4], attributes: [
    .font: NSFont.systemFont(ofSize: 52, weight: .regular), .foregroundColor: NSColor(white: 1, alpha: 0.72), .paragraphStyle: para])
title.draw(in: NSRect(x: 120, y: CGFloat(H) - 250, width: CGFloat(W) - 240, height: 140))
sub.draw(in: NSRect(x: 120, y: CGFloat(H) - 340, width: CGFloat(W) - 240, height: 80))
_ = ctx
NSGraphicsContext.restoreGraphicsState()
// App Store wants no alpha: flatten to RGB.
let cg = rep.cgImage!
let flat = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
flat.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
let out = NSBitmapImageRep(cgImage: flat.makeImage()!)
try! out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))

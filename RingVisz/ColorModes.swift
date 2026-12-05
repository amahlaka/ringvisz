import AppKit

/// Ways the ring's color can follow the music.
enum ReactiveStyle: String, CaseIterable {
    /// Hue drifts around the color wheel, faster when the music is busy; bass hits nudge it.
    case rainbow
    /// Fixed hue per frequency: bass red → treble violet; loud bands glow brighter.
    case spectrum
    /// Color by loudness: deep blue when quiet → magenta → red → orange → near-white at peaks.
    case heat
    /// Every beat jumps to a new color and flashes toward white, then fades back.
    case pulse
    /// Palette taken from the current album cover (Spotify or Apple Music).
    case albumArt

    var title: String {
        switch self {
        case .rainbow: return "Rainbow Drift"
        case .spectrum: return "Frequency Spectrum"
        case .heat: return "Heat"
        case .pulse: return "Beat Pulse"
        case .albumArt: return "Album Art"
        }
    }
}

enum RingColor: Equatable {
    case solid(NSColor)
    case reactive(ReactiveStyle)

    var isReactive: Bool { if case .reactive = self { return true } else { return false } }
}

extension NSColor {
    /// Linear blend in sRGB.
    func blended(to other: NSColor, _ t: CGFloat) -> NSColor {
        let a = usingColorSpace(.sRGB) ?? self, b = other.usingColorSpace(.sRGB) ?? other
        let t = max(0, min(1, t))
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t,
                       alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    convenience init?(hex: String) {
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

enum Palette {
    /// Heat-map stops from quiet to loud.
    static let heat: [NSColor] = [
        NSColor(hue: 0.64, saturation: 0.9, brightness: 0.55, alpha: 1),
        NSColor(hue: 0.80, saturation: 0.8, brightness: 0.85, alpha: 1),
        NSColor(hue: 0.98, saturation: 0.9, brightness: 1.0, alpha: 1),
        NSColor(hue: 0.08, saturation: 0.95, brightness: 1.0, alpha: 1),
        NSColor(hue: 0.14, saturation: 0.25, brightness: 1.0, alpha: 1),
    ]

    /// Samples a palette (evenly spaced stops) at t in 0…1.
    static func sample(_ stops: [NSColor], _ t: CGFloat) -> NSColor {
        guard stops.count > 1 else { return stops.first ?? .white }
        let x = max(0, min(1, t)) * CGFloat(stops.count - 1)
        let i = min(Int(x), stops.count - 2)
        return stops[i].blended(to: stops[i + 1], x - CGFloat(i))
    }

    /// Up to `count` vivid, distinct colors from an image (hue buckets weighted by saturation × brightness).
    static func dominantColors(of image: NSImage, count: Int = 3) -> [NSColor] {
        let side = 24
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        let buckets = 18
        var weight = [CGFloat](repeating: 0, count: buckets)
        var sums = [(r: CGFloat, g: CGFloat, b: CGFloat)](repeating: (0, 0, 0), count: buckets)
        var grayTotal: CGFloat = 0, grayBright: CGFloat = 0
        for y in 0..<side {
            for x in 0..<side {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let s = c.saturationComponent, v = c.brightnessComponent
                if s < 0.18 || v < 0.15 {
                    grayTotal += 1; grayBright += v
                    continue
                }
                let w = s * v * v
                let i = min(buckets - 1, Int(c.hueComponent * CGFloat(buckets)))
                weight[i] += w
                sums[i].r += c.redComponent * w; sums[i].g += c.greenComponent * w; sums[i].b += c.blueComponent * w
            }
        }
        var picked: [NSColor] = []
        var used = Set<Int>()
        for _ in 0..<count {
            guard let best = (0..<buckets).filter({ !used.contains($0) && weight[$0] > 0.5 })
                    .max(by: { weight[$0] < weight[$1] }) else { break }
            // Skip direct neighbours so the palette has some spread.
            used.formUnion([best, (best + 1) % buckets, (best - 1 + buckets) % buckets])
            let w = weight[best]
            let c = NSColor(srgbRed: sums[best].r / w, green: sums[best].g / w, blue: sums[best].b / w, alpha: 1)
            // Push toward vivid so it reads on the ring.
            picked.append(NSColor(hue: c.hueComponent, saturation: max(0.55, c.saturationComponent),
                                  brightness: max(0.8, c.brightnessComponent), alpha: 1))
        }
        if picked.isEmpty {
            // Black-and-white cover: use soft whites.
            let v = grayTotal > 0 ? max(0.7, grayBright / grayTotal) : 0.9
            picked = [NSColor(white: v, alpha: 1), NSColor(white: 1, alpha: 1)]
        }
        return picked
    }
}

import AppKit
import QuartzCore

enum ChannelMode: String {
    /// L+R mix, mirrored left/right so the ring is symmetric.
    case mono
    /// Right channel on the right half of the ring, left channel on the left half.
    case stereo
}

enum FillStyle: String, CaseIterable {
    case none, solid, blackHole, mirror
}

/// Draws the spectrum as a jagged ring, plus a couple of delayed "echo" traces.
final class RingView: NSView {
    private let tap: AudioTap
    private let analyzer: SpectrumAnalyzer
    private var displayLink: CADisplayLink?

    // Layer tree: root › glow (shadow) › [traceContainer] or [gradient masked by traceContainer]
    private let glow = CALayer()
    private let traceContainer = CALayer()
    private let gradient = CAGradientLayer()
    private let traces: [CAShapeLayer]

    // Fill styles
    private let fillShape = CAShapeLayer()       // solid fill (inside traceContainer, so it takes the ring color)
    private let mirrors: [CAShapeLayer] = (0..<7).map { _ in CAShapeLayer() }  // infinity mirror copies
    private let mirrorStep = 3                   // frames of delay between mirror levels
    private let mirrorScale: CGFloat = 0.8       // each reflection is this much smaller
    private let backdrop = CAShapeLayer()        // dark glass behind the mirror tunnel
    private let hole = CALayer()                 // black hole, masked to the ring shape
    private let holeMask = CAShapeLayer()
    private let holeSwirl = CAGradientLayer()
    private let holeCore = CAGradientLayer()
    private var swirlAngle: CGFloat = 0
    private var accent: NSColor = .white
    var fillStyle: FillStyle = .none { didSet { applyColor() } }
    /// Opacity of the fill: the dark glass in Infinity Mirror, the black core of Black Hole,
    /// and the colored fill in Solid Color. 0 = see-through, 1 = opaque.
    var fillOpacity: CGFloat = 0.7 { didSet { applyColor() } }
    /// Overall brightness of the ring, 0…1 (0.6 = the original look). Low values dim the lines and
    /// drop the glow; high values widen the glow, thicken the lines slightly and push colors toward white-hot.
    var brightness: CGFloat = 0.6 { didSet { applyColor() } }
    /// How far colors are blended toward white (only above the default brightness).
    private var whiteBoost: CGFloat { max(0, brightness - 0.6) / 0.4 * 0.45 }
    var channelMode: ChannelMode = .mono
    private let traceDelays = [0, 4, 9]        // frames behind the live trace
    private let traceAlphas: [Float] = [0.95, 0.55, 0.25]
    private var history: [[CGFloat]] = []
    private let debug = ProcessInfo.processInfo.environment["RINGVISZ_DEBUG"] != nil
    private var frameCount = 0

    // Reactive color state
    private var baseHue: CGFloat = CGFloat.random(in: 0..<1)
    private var hueKick: CGFloat = 0
    private var slowBass: CGFloat = 0
    private var lastTick: CFTimeInterval = CACurrentMediaTime()

    var ringColor: RingColor = .solid(NSColor(white: 0.92, alpha: 1)) { didSet { applyColor() } }
    /// How radically the ring deforms, 0…1 (0.4 = the original look).
    var intensity: CGFloat = 0.4 { didSet { needsLayout = true } }

    /// How far the spectrum pushes the ring outward, as a fraction of the resting radius.
    private var amplitude: CGFloat { 0.42 * pow(3, (intensity - 0.4) / 0.6) }
    /// >1 makes loud bands spike harder relative to quiet ones.
    private var contrast: CGFloat { 1 + max(0, intensity - 0.4) * 1.3 }
    /// Resting radius as a fraction of the view size; shrinks at high intensity so spikes fit in the window.
    private var baseRadiusFraction: CGFloat { min(0.30, 0.47 / (1 + amplitude)) }
    var onResize: ((CGFloat) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    /// Optional view shown inside the ring (song info / controls).
    var centerView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let centerView { addSubview(centerView) }
            needsLayout = true
        }
    }

    init(tap: AudioTap, analyzer: SpectrumAnalyzer) {
        self.tap = tap
        self.analyzer = analyzer
        traces = (0..<3).map { _ in CAShapeLayer() }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear

        let noAnim: [String: CAAction] = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(),
                                           "colors": NSNull(), "shadowColor": NSNull(), "contents": NSNull()]
        glow.actions = noAnim
        traceContainer.actions = noAnim
        gradient.actions = noAnim
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 1.0)

        glow.shadowOpacity = 0.6
        glow.shadowRadius = 4
        glow.shadowOffset = .zero

        for l in [backdrop, hole, holeMask, holeSwirl, holeCore, fillShape] as [CALayer] { l.actions = noAnim }
        holeSwirl.type = .conic
        holeSwirl.startPoint = CGPoint(x: 0.5, y: 0.5)
        holeSwirl.endPoint = CGPoint(x: 0.5, y: 1)
        holeCore.type = .radial
        holeCore.startPoint = CGPoint(x: 0.5, y: 0.5)
        holeCore.locations = [0, 0.5, 0.56, 0.62, 0.86, 1]
        hole.addSublayer(holeSwirl)
        hole.addSublayer(holeCore)
        hole.mask = holeMask
        layer?.addSublayer(backdrop)
        layer?.addSublayer(hole)
        layer?.addSublayer(glow)

        traceContainer.addSublayer(fillShape)
        for m in mirrors {
            m.fillColor = nil
            m.lineJoin = .round
            m.actions = noAnim
            traceContainer.addSublayer(m)
        }

        for (i, t) in traces.enumerated().reversed() {
            t.fillColor = nil
            t.lineJoin = .round
            t.lineCap = .round
            t.opacity = traceAlphas[i]
            t.actions = noAnim
            traceContainer.addSublayer(t)
        }
        applyColor()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override var mouseDownCanMoveWindow: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Full screen hooks: double-click and Esc leave it; mouse movement shows controls for a moment.
    var onDoubleClick: (() -> Void)?
    var onCancel: (() -> Void)?
    var onMouseMoved: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() }
        super.mouseDown(with: event)
    }

    override func mouseMoved(with event: NSEvent) { onMouseMoved?() }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
        if dy != 0 { onResize?(dy) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        displayLink?.invalidate()
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [glow, traceContainer, gradient, backdrop, hole, holeMask, holeCore, fillShape] as [CALayer] { l.frame = bounds }
        for m in mirrors { m.frame = bounds }
        // Square swirl layer centred on the ring, big enough to cover rotated corners.
        let side = max(bounds.width, bounds.height) * 1.5
        holeSwirl.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        holeSwirl.position = CGPoint(x: bounds.midX, y: bounds.midY)
        for t in traces {
            t.frame = bounds
            t.contentsScale = window?.backingScaleFactor ?? 2
        }
        CATransaction.commit()
        // The center content sits inside the ring's resting circle.
        let d = min(bounds.width, bounds.height) * baseRadiusFraction * 2 * 0.86
        centerView?.frame = NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)
    }

    private func applyColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch ringColor {
        case .solid(let c):
            gradient.mask = nil
            gradient.removeFromSuperlayer()
            traceContainer.removeFromSuperlayer()
            glow.addSublayer(traceContainer)
            let lit = c.blended(to: .white, whiteBoost)
            for t in traces { t.strokeColor = lit.cgColor }
            for m in mirrors { m.strokeColor = lit.cgColor }
            fillShape.fillColor = c.withAlphaComponent(fillOpacity).cgColor
            accent = c
            glow.shadowColor = c.cgColor
        case .reactive(_):
            traceContainer.removeFromSuperlayer()
            for t in traces { t.strokeColor = NSColor.white.cgColor }
            for m in mirrors { m.strokeColor = NSColor.white.cgColor }
            fillShape.fillColor = NSColor(white: 1, alpha: fillOpacity).cgColor
            glow.addSublayer(gradient)
            gradient.mask = traceContainer
        }
        backdrop.fillColor = NSColor(white: 0, alpha: fillOpacity).cgColor
        glow.opacity = Float(min(1, 0.15 + brightness / 0.6 * 0.85))
        glow.shadowOpacity = Float(min(1, brightness * 1.1))
        glow.shadowRadius = 4 * pow(brightness / 0.6, 1.6)
        fillShape.isHidden = fillStyle != .solid
        mirrors.forEach { $0.isHidden = fillStyle != .mirror }
        backdrop.isHidden = fillStyle != .mirror
        hole.isHidden = fillStyle != .blackHole
        CATransaction.commit()
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.1, now - lastTick))
        lastTick = now

        // `bands` (mono) drives colors and bass; `rightSide`/`leftSide` drive the shape.
        let bands: [Float], rightSide: [Float], leftSide: [Float]
        switch channelMode {
        case .mono:
            bands = analyzer.process(tap.buffer, sampleRate: tap.sampleRate)
            rightSide = bands
            leftSide = bands
        case .stereo:
            let (l, r) = analyzer.processStereo(tap.buffer, sampleRate: tap.sampleRate)
            bands = zip(l, r).map { ($0 + $1) / 2 }
            rightSide = r
            leftSide = l
        }
        if debug {
            frameCount += 1
            if frameCount % 60 == 0 {
                let avg = { (x: [Float]) in x.reduce(0, +) / Float(max(1, x.count)) }
                let diff = zip(leftSide, rightSide).map { abs($0 - $1) }.max() ?? 0
                NSLog("RingVisz bands avg: %.3f max: %.3f  L: %.3f R: %.3f maxLRdiff: %.3f", avg(bands), bands.max() ?? 0, avg(leftSide), avg(rightSide), diff)
            }
        }
        let n = bands.count
        // Points run clockwise from the top: the first half is the ring's right side, the second
        // half its left side (mirrored). Bass sits at the top, treble at the bottom.
        var disp = [CGFloat](repeating: 0, count: n * 2)
        for i in 0..<(n * 2) {
            disp[i] = CGFloat(i < n ? rightSide[i] : leftSide[2 * n - 1 - i])
        }
        // Light circular 1-2-1 smoothing: keeps the jaggedness but removes single-point spikes.
        var smooth = disp
        let m = disp.count
        for i in 0..<m {
            smooth[i] = (disp[(i - 1 + m) % m] + 2 * disp[i] + disp[(i + 1) % m]) / 4
        }
        let k = contrast
        if k != 1 { for i in 0..<m { smooth[i] = pow(smooth[i], k) } }

        history.insert(smooth, at: 0)
        let keep = max(traceDelays.max() ?? 0, mirrors.count * mirrorStep) + 1
        while history.count > keep { history.removeLast() }

        let bass = CGFloat(bands.prefix(6).reduce(0, +) / 6)
        let energy = CGFloat(bands.reduce(0, +) / Float(max(1, n)))
        let size = min(bounds.width, bounds.height)
        let baseR = size * baseRadiusFraction
        let lineWidth = max(1.5, size * 0.008) * (0.7 + 0.5 * brightness)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius = baseR * (1 + 0.035 * bass * amplitude / 0.42)
        let amp = baseR * amplitude
        for (i, t) in traces.enumerated() {
            let idx = min(traceDelays[i], history.count - 1)
            t.lineWidth = lineWidth
            t.path = ringPath(history[idx], radius: radius, amp: amp)
        }
        if case .reactive(let style) = ringColor {
            updateReactiveColors(style: style, bands: bands, bass: bass, energy: energy, dt: dt)
        }
        updateFill(livePath: traces[0].path, radius: radius, amp: amp, energy: energy, lineWidth: lineWidth, dt: dt)
        CATransaction.commit()
    }

    private func updateFill(livePath: CGPath?, radius: CGFloat, amp: CGFloat, energy: CGFloat, lineWidth: CGFloat, dt: CGFloat) {
        switch fillStyle {
        case .none:
            break
        case .solid:
            fillShape.path = livePath
        case .mirror:
            // Each reflection is smaller, dimmer and a few frames older, like a tunnel of mirrors.
            backdrop.path = livePath
            for (j, m) in mirrors.enumerated() {
                let level = CGFloat(j + 1)
                let scale = pow(mirrorScale, level)
                let idx = min((j + 1) * mirrorStep, history.count - 1)
                m.path = ringPath(history[idx], radius: radius * scale, amp: amp * scale)
                m.lineWidth = lineWidth * sqrt(scale)
                m.opacity = Float(0.8 * pow(0.74, level))
            }
        case .blackHole:
            holeMask.path = livePath
            // Event horizon: black core, thin bright photon ring, glowing accretion edge.
            let a = accent
            let c = { (alpha: CGFloat) in a.withAlphaComponent(alpha).cgColor }
            let dark = NSColor(white: 0, alpha: fillOpacity).cgColor
            holeCore.colors = [dark, dark, c(0.55 + 0.4 * energy),
                               NSColor(white: 0, alpha: fillOpacity * 0.92).cgColor, c(0.25), c(0.9)]
            // The swirl sits under the core; fade it with the core so a see-through hole stays clean.
            holeSwirl.opacity = Float(0.35 + 0.65 * fillOpacity)
            let reach = radius + amp * 0.35
            holeCore.endPoint = CGPoint(x: 0.5 + reach / max(1, bounds.width), y: 0.5 + reach / max(1, bounds.height))
            // Swirling accretion disk, spinning faster when the music is busier.
            var swirl: [CGColor] = []
            for k in 0..<16 { swirl.append(c(k % 2 == 0 ? 0.05 : 0.45)) }
            swirl.append(swirl[0])
            holeSwirl.colors = swirl
            swirlAngle -= dt * (0.4 + 3.0 * energy)
            holeSwirl.setAffineTransform(CGAffineTransform(rotationAngle: swirlAngle))
        }
    }

    /// Album-art palette for `.albumArt`; the ring eases toward a new palette over about a second.
    var artPalette: [NSColor] = []
    private var shownPalette: [NSColor] = []
    private var flash: CGFloat = 0

    /// Computes the gradient for the reactive styles. Each style colors 13 stops along one half of
    /// the ring (bass at the top → treble at the bottom), mirrored to the other half.
    private func updateReactiveColors(style: ReactiveStyle, bands: [Float], bass: CGFloat, energy: CGFloat, dt: CGFloat) {
        // Beat detection shared by the styles: a quick rise in bass above its slow average.
        let beat = bass - slowBass > 0.22
        slowBass += (bass - slowBass) * min(1, dt * 4)
        if beat {
            hueKick += style == .pulse ? 0.0 : 0.07
            if style == .pulse && flash < 0.5 { baseHue = (baseHue + 0.13 + 0.1 * bass).truncatingRemainder(dividingBy: 1) }
            flash = 1
        }
        flash = max(0, flash - dt * 3.5)
        let kickStep = hueKick * min(1, dt * 6)
        hueKick -= kickStep
        if style == .rainbow {
            baseHue = (baseHue + dt * (0.015 + 0.12 * energy) + kickStep).truncatingRemainder(dividingBy: 1)
        }
        if style == .albumArt { easePalette(dt: dt) }

        let stops = 12
        let n = bands.count
        var half: [CGColor] = []
        for k in 0...stops {
            let lo = k * n / (stops + 1), hi = max(lo + 1, (k + 1) * n / (stops + 1))
            let v = CGFloat(bands[lo..<min(hi, n)].reduce(0, +)) / CGFloat(min(hi, n) - lo)
            let t = CGFloat(k) / CGFloat(stops)
            let color: NSColor
            switch style {
            case .rainbow:
                let hue = (baseHue + 0.33 * t).truncatingRemainder(dividingBy: 1)
                color = NSColor(hue: hue, saturation: 0.55 + 0.45 * v, brightness: 0.75 + 0.25 * v, alpha: 1)
            case .spectrum:
                color = NSColor(hue: 0.78 * t, saturation: 0.9 - 0.25 * v, brightness: 0.5 + 0.5 * v, alpha: 1)
            case .heat:
                color = Palette.sample(Palette.heat, min(1, 0.65 * v + 0.55 * energy))
            case .pulse:
                let base = NSColor(hue: (baseHue + 0.06 * t).truncatingRemainder(dividingBy: 1),
                                   saturation: 0.85, brightness: 0.6 + 0.4 * v, alpha: 1)
                color = base.blended(to: .white, flash * 0.75)
            case .albumArt:
                let pal = shownPalette.isEmpty ? [NSColor(white: 0.92, alpha: 1)] : shownPalette
                // Walk through the cover's colors around the ring; loud bands brighten toward white.
                let c = Palette.sample(pal + [pal[0]], t)
                color = c.blended(to: .white, v * 0.35 + flash * 0.2)
            }
            half.append((whiteBoost > 0 ? color.blended(to: .white, whiteBoost) : color).cgColor)
        }
        gradient.colors = half + half.reversed().dropFirst()
        glow.shadowColor = half[0]
        accent = NSColor(cgColor: half[0]) ?? .white
    }

    private func easePalette(dt: CGFloat) {
        let target = artPalette
        guard !target.isEmpty else { return }
        if shownPalette.count != target.count { shownPalette = target; return }
        let t = min(1, dt * 2.5)
        shownPalette = zip(shownPalette, target).map { $0.blended(to: $1, t) }
    }

    private func ringPath(_ d: [CGFloat], radius: CGFloat, amp: CGFloat) -> CGPath {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let p = CGMutablePath()
        let m = d.count
        for i in 0..<m {
            let theta = .pi / 2 - (CGFloat(i) + 0.5) / CGFloat(m) * 2 * .pi
            let r = radius + amp * d[i]
            let pt = CGPoint(x: c.x + r * cos(theta), y: c.y + r * sin(theta))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

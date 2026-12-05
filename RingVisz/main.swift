import AppKit
import Combine
import SwiftUI

final class FloatingPanel: NSPanel {
    /// Only in full screen, so Esc reaches the ring; otherwise the ring never takes focus.
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let tap = AudioTap()
    private let analyzer = SpectrumAnalyzer()
    private let nowPlaying = NowPlayingModel()
    private var panel: FloatingPanel!
    private var ringView: RingView!
    private var statusItem: NSStatusItem!
    private let statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private let defaults = UserDefaults.standard

    private let sizes: [(String, CGFloat)] = [("Small", 220), ("Medium", 340), ("Large", 500), ("Extra Large", 800)]
    private let sensitivities: [(String, Float)] = [("Low", 0.75), ("Normal", 1.0), ("High", 1.4)]
    private let solidColors: [(String, NSColor)] = [
        ("White", NSColor(white: 0.92, alpha: 1)),
        ("Green", NSColor(red: 0.12, green: 0.84, blue: 0.38, alpha: 1)),
        ("Mint", NSColor(red: 0.55, green: 1.0, blue: 0.80, alpha: 1)),
        ("Cyan", NSColor(red: 0.35, green: 0.85, blue: 1.0, alpha: 1)),
        ("Ice Blue", NSColor(red: 0.70, green: 0.86, blue: 1.0, alpha: 1)),
        ("Electric Blue", NSColor(red: 0.20, green: 0.45, blue: 1.0, alpha: 1)),
        ("Purple", NSColor(red: 0.66, green: 0.42, blue: 1.0, alpha: 1)),
        ("Pink", NSColor(red: 1.0, green: 0.45, blue: 0.75, alpha: 1)),
        ("Red", NSColor(red: 1.0, green: 0.27, blue: 0.27, alpha: 1)),
        ("Orange", NSColor(red: 1.0, green: 0.58, blue: 0.20, alpha: 1)),
        ("Gold", NSColor(red: 1.0, green: 0.82, blue: 0.35, alpha: 1)),
    ]
    private var customColor = NSColor(red: 1.0, green: 0.45, blue: 0.75, alpha: 1)
    private var colorChoice = "reactive:rainbow"   // reactive:<style> | solid:<name> | custom
    private var cancellables = Set<AnyCancellable>()
    // Full screen
    private var windowedFrame: NSRect?
    private var windowedClickThrough = false
    private var hoverTimer: Timer?
    private var resignObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private var isFullScreen: Bool { windowedFrame != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let side = CGFloat(defaults.object(forKey: "size") as? Double ?? 340)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = NSRect(x: screen.maxX - side - 40, y: screen.minY + 40, width: side, height: side)

        panel = FloatingPanel(contentRect: rect,
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.setFrameAutosaveName("RingViszPanel")

        ringView = RingView(tap: tap, analyzer: analyzer)
        ringView.onResize = { [weak self] delta in self?.resize(by: delta) }
        ringView.onHoverChanged = { [weak self] h in
            guard let self, !self.isFullScreen else { return }
            self.nowPlaying.hovering = h
        }
        ringView.onDoubleClick = { [weak self] in self?.setFullScreen(false) }
        ringView.onCancel = { [weak self] in self?.setFullScreen(false) }
        ringView.onMouseMoved = { [weak self] in self?.fullScreenMouseMoved() }
        panel.contentView = ringView

        let host = CenterHostingView(rootView: CenterView(model: nowPlaying))
        host.sizingOptions = []
        ringView.centerView = host

        if let hex = defaults.string(forKey: "customColor"), let c = NSColor(hex: hex) { customColor = c }
        if let choice = defaults.string(forKey: "colorChoice") {
            colorChoice = choice == "solid:Spotify Green" ? "solid:Green" : choice  // renamed
        } else if let legacy = defaults.string(forKey: "colorName") {  // older versions
            colorChoice = legacy == "Reactive" ? "reactive:rainbow" : "solid:" + legacy
        }
        applyColorChoice()
        // Album Art colors: re-extract the palette whenever the cover changes.
        nowPlaying.$artwork
            .receive(on: DispatchQueue.main)
            .sink { [weak self] img in
                let pal = img.map { Palette.dominantColors(of: $0) } ?? []
                if ProcessInfo.processInfo.environment["RINGVISZ_DEBUG"] != nil {
                    NSLog("RingVisz art palette: %@", pal.map(\.hexString).joined(separator: " "))
                }
                self?.ringView.artPalette = pal
            }
            .store(in: &cancellables)
        // Older versions stored on/off booleans for info and art.
        func legacy(_ key: String) -> DisplayMode? {
            defaults.object(forKey: key) == nil ? nil : (defaults.bool(forKey: key) ? .always : .off)
        }
        nowPlaying.infoMode = DisplayMode(rawValue: defaults.string(forKey: "infoMode") ?? "") ?? legacy("showInfo") ?? .always
        nowPlaying.artMode = DisplayMode(rawValue: defaults.string(forKey: "artMode") ?? "") ?? legacy("showArt") ?? .always
        nowPlaying.controls = DisplayMode(rawValue: defaults.string(forKey: "controls") ?? "") ?? .hover
        analyzer.sensitivity = Float(defaults.object(forKey: "sensitivity") as? Double ?? 1.0)
        ringView.intensity = CGFloat(defaults.object(forKey: "intensity") as? Double ?? 0.4)
        ringView.channelMode = ChannelMode(rawValue: defaults.string(forKey: "channels") ?? "") ?? .mono
        ringView.brightness = CGFloat(defaults.object(forKey: "brightness") as? Double ?? 0.6)
        ringView.fillOpacity = CGFloat(defaults.object(forKey: "fillOpacity") as? Double ?? 0.7)
        ringView.fillStyle = FillStyle(rawValue: defaults.string(forKey: "fillStyle") ?? "") ?? .none
        panel.ignoresMouseEvents = defaults.bool(forKey: "clickThrough")
        tap.source = CaptureSource(storage: defaults.string(forKey: "source") ?? "") ?? .spotify
        #if DEBUG
        // Testing aid: RINGVISZ_SOURCE=app:com.apple.Music (same format as the saved setting).
        if let s = ProcessInfo.processInfo.environment["RINGVISZ_SOURCE"], let src = CaptureSource(storage: s) { tap.source = src }
        #endif
        nowPlaying.pinnedPlayer = tap.source.player

        panel.orderFrontRegardless()
        setupMenu()

        tap.onStatus = { [weak self] msg in
            NSLog("RingVisz status: %@", msg); DispatchQueue.main.async { self?.statusLine.title = msg }
        }
        if ProcessInfo.processInfo.environment["RINGVISZ_DEBUG"] != nil {
            for a in AudioTap.audioApps() { NSLog("RingVisz app: %@ (%@) playing=%d", a.name, a.bundleID, a.isPlaying ? 1 : 0) }
            for d in AudioTap.inputDevices() { NSLog("RingVisz input: %@ bt=%d", d.name, d.isBluetooth ? 1 : 0) }
        }
        tap.start()
        nowPlaying.start()
        #if DEBUG
        if ProcessInfo.processInfo.environment["RINGVISZ_FULLSCREEN"] != nil { setFullScreen(true) }
        if ProcessInfo.processInfo.environment["RINGVISZ_DEMO"] != nil {
            nowPlaying.showDemoTrack(title: "Neon Drift", artist: "Aurora Lines", album: "Night Signals",
                                     duration: 214, position: 92, artwork: Self.demoCover())
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        tap.stop()
    }

    private func resize(by delta: CGFloat) {
        guard !isFullScreen else { return }
        var f = panel.frame
        let maxSide = min(1400, (panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 900)
        let newSide = max(140, min(maxSide, f.width + delta))
        f.origin.x -= (newSide - f.width) / 2
        f.origin.y -= (newSide - f.height) / 2
        f.size = NSSize(width: newSide, height: newSide)
        panel.setFrame(f, display: true)
        defaults.set(Double(newSide), forKey: "size")
    }

    // MARK: - Menu bar

    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "circle.dashed", accessibilityDescription: "RingVisz")
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        statusLine.menu?.removeItem(statusLine)
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        let show = NSMenuItem(title: panel.isVisible ? "Hide Visualizer" : "Show Visualizer", action: #selector(toggleVisible), keyEquivalent: "")
        show.target = self
        menu.addItem(show)

        let full = NSMenuItem(title: "Full Screen", action: #selector(toggleFullScreen), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.control, .command]
        full.target = self
        full.state = isFullScreen ? .on : .off
        full.toolTip = "Fills the screen with black. Press Esc or double-click to leave."
        menu.addItem(full)

        let click = NSMenuItem(title: "Click-Through (lock in place)", action: #selector(toggleClickThrough), keyEquivalent: "")
        click.target = self
        click.state = (isFullScreen ? windowedClickThrough : panel.ignoresMouseEvents) ? .on : .off
        menu.addItem(click)
        menu.addItem(.separator())

        let sourceItem = NSMenuItem(title: "Audio Source", action: nil, keyEquivalent: "")
        let sourceMenu = NSMenu()
        sourceMenu.delegate = self  // filled in menuNeedsUpdate, so the app/device list is current
        sourceItem.submenu = sourceMenu
        menu.addItem(sourceItem)
        let channels: [(String, ChannelMode)] = [("Mono (mirrored)", .mono), ("Stereo (left | right)", .stereo)]
        menu.addItem(submenu("Channels", items: channels.map { ($0.0, ringView.channelMode == $0.1) }, action: #selector(pickChannels(_:))))
        let current = isFullScreen ? windowedFrame?.width ?? 0 : panel.frame.width
        menu.addItem(submenu("Size", items: sizes.map { ($0.0, abs(current - $0.1) < 1) }, action: #selector(pickSize(_:))))
        let fills: [(String, FillStyle)] = [("None", .none), ("Solid Color", .solid), ("Black Hole", .blackHole), ("Infinity Mirror", .mirror)]
        menu.addItem(submenu("Fill", items: fills.map { ($0.0, ringView.fillStyle == $0.1) }, action: #selector(pickFill(_:))))
        if ringView.fillStyle != .none {
            menu.addItem(sliderItem("Fill Opacity", endLabel: "opaque", value: ringView.fillOpacity, action: #selector(fillOpacityChanged(_:))))
        }
        menu.addItem(sliderItem("Brightness", endLabel: "brilliant", value: ringView.brightness, action: #selector(brightnessChanged(_:))))
        menu.addItem(sliderItem("Shape Intensity", endLabel: "extreme", value: ringView.intensity, action: #selector(intensityChanged(_:))))
        menu.addItem(submenu("Sensitivity", items: sensitivities.map { ($0.0, abs(analyzer.sensitivity - $0.1) < 0.01) }, action: #selector(pickSensitivity(_:))))
        menu.addItem(colorMenu())
        menu.addItem(.separator())

        let modes: [(String, DisplayMode)] = [("Off", .off), ("On Hover", .hover), ("Always", .always)]
        menu.addItem(submenu("Song Info", items: modes.map { ($0.0, nowPlaying.infoMode == $0.1) }, action: #selector(pickInfo(_:))))
        menu.addItem(submenu("Album Art", items: modes.map { ($0.0, nowPlaying.artMode == $0.1) }, action: #selector(pickArt(_:))))
        menu.addItem(submenu("Playback Controls", items: modes.map { ($0.0, nowPlaying.controls == $0.1) }, action: #selector(pickControls(_:))))
        menu.addItem(.separator())

        let hint = NSMenuItem(title: "Drag to move · scroll over the ring to resize", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(NSMenuItem(title: "Quit RingVisz", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func submenu(_ title: String, items: [(String, Bool)], action: Selector) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (i, (name, on)) in items.enumerated() {
            let item = NSMenuItem(title: name, action: action, keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = on ? .on : .off
            sub.addItem(item)
        }
        parent.submenu = sub
        return parent
    }

    @objc private func toggleVisible() {
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        rebuildMenu()
    }

    @objc private func toggleClickThrough() {
        guard !isFullScreen else { return }
        panel.ignoresMouseEvents.toggle()
        defaults.set(panel.ignoresMouseEvents, forKey: "clickThrough")
        rebuildMenu()
    }

    @objc private func pickSource(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let src = CaptureSource(storage: raw) else { return }
        tap.source = src
        nowPlaying.pinnedPlayer = src.player
        defaults.set(src.storage, forKey: "source")
    }

    // MARK: - Audio Source submenu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let apps = AudioTap.audioApps()
        let current = tap.source

        func add(_ title: String, _ src: CaptureSource, playing: Bool = false, note: String? = nil, to m: NSMenu) {
            let item = NSMenuItem(title: title, action: #selector(pickSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = src.storage
            item.state = src == current ? .on : .off
            if playing { item.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "playing") }
            if let note { item.toolTip = note }
            m.addItem(item)
        }
        func header(_ title: String) {
            menu.addItem(.separator())
            if #available(macOS 14.0, *) { menu.addItem(.sectionHeader(title: title)) }
        }

        let playerIDs = Set(Player.allCases.map(\.bundleID))
        for p in Player.allCases {
            let playing = apps.first { $0.bundleID == p.bundleID }?.isPlaying ?? false
            add(p == .music ? "Apple Music" : p.name, .app(p.bundleID), playing: playing, to: menu)
        }
        add("All System Audio", .system, to: menu)

        // Other apps with audio open right now (plus the selected one, even if it's quiet/closed).
        var others = apps.filter { !playerIDs.contains($0.bundleID) }
        if case .app(let bid) = current, !playerIDs.contains(bid), !others.contains(where: { $0.bundleID == bid }) {
            others.append(AudioApp(bundleID: bid, name: AudioTap.appName(bid), isPlaying: false))
        }
        header("Apps")
        if others.isEmpty {
            let none = NSMenuItem(title: "No other apps using audio", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for app in others { add(app.name, .app(app.bundleID), playing: app.isPlaying, to: menu) }

        let inputs = AudioTap.inputDevices()
        if !inputs.isEmpty {
            header("Inputs")
            for dev in inputs {
                add(dev.isBluetooth ? "\(dev.name) (lowers Bluetooth audio quality)" : dev.name, .input(dev.uid),
                    note: dev.isBluetooth ? "Using a Bluetooth headset's mic switches it to a low-quality call mode." : nil,
                    to: menu)
            }
        }
    }

    @objc private func pickSize(_ sender: NSMenuItem) {
        setFullScreen(false)
        resize(by: sizes[sender.tag].1 - panel.frame.width)
        if sizes[sender.tag].0 == "Extra Large", let screen = panel.screen ?? NSScreen.main {
            // Big enough to be the centerpiece: put it in the middle of the screen.
            let v = screen.visibleFrame, f = panel.frame
            panel.setFrameOrigin(NSPoint(x: v.midX - f.width / 2, y: v.midY - f.height / 2))
        }
        rebuildMenu()
    }

    #if DEBUG
    /// A made-up album cover for screenshots: a neon horizon with a glowing sun.
    static func demoCover() -> NSImage {
        NSImage(size: NSSize(width: 640, height: 640), flipped: false) { r in
            NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.36, blue: 0.62, alpha: 1),
                                NSColor(srgbRed: 0.42, green: 0.16, blue: 0.78, alpha: 1),
                                NSColor(srgbRed: 0.05, green: 0.04, blue: 0.20, alpha: 1)])!
                .draw(in: r, angle: -90)
            // Sun with horizontal cut-outs.
            let sun = NSRect(x: r.midX - 170, y: r.midY - 110, width: 340, height: 340)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(ovalIn: sun).addClip()
            NSGradient(colors: [NSColor(srgbRed: 1.0, green: 0.85, blue: 0.35, alpha: 1),
                                NSColor(srgbRed: 1.0, green: 0.35, blue: 0.45, alpha: 1)])!.draw(in: sun, angle: -90)
            NSColor(srgbRed: 0.55, green: 0.18, blue: 0.70, alpha: 1).setFill()
            for i in 0..<6 {
                let h = CGFloat(4 + i * 3)
                NSRect(x: sun.minX, y: sun.minY + 20 + CGFloat(i) * 26, width: sun.width, height: h).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            // Grid floor.
            NSColor(srgbRed: 0.06, green: 0.03, blue: 0.18, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: r.width, height: r.midY - 110).fill()
            NSColor(srgbRed: 0.25, green: 0.95, blue: 1.0, alpha: 0.8).setStroke()
            let floorTop = r.midY - 110
            for i in 0...8 {
                let y = floorTop * pow(CGFloat(i) / 8, 1.8)
                let p = NSBezierPath(); p.move(to: NSPoint(x: 0, y: y)); p.line(to: NSPoint(x: r.width, y: y)); p.lineWidth = 2; p.stroke()
            }
            for i in -8...8 {
                let p = NSBezierPath()
                p.move(to: NSPoint(x: r.midX + CGFloat(i) * 18, y: floorTop))
                p.line(to: NSPoint(x: r.midX + CGFloat(i) * 120, y: 0)); p.lineWidth = 2; p.stroke()
            }
            return true
        }
    }
    #endif

    // MARK: - Full screen

    @objc private func toggleFullScreen() { setFullScreen(!isFullScreen) }

    private func setFullScreen(_ on: Bool) {
        guard on != isFullScreen else { return }
        if on {
            guard let screen = panel.screen ?? NSScreen.main else { return }
            windowedFrame = panel.frame
            windowedClickThrough = panel.ignoresMouseEvents
            panel.ignoresMouseEvents = false
            panel.isMovable = false
            panel.backgroundColor = .black
            panel.level = .screenSaver
            panel.setFrame(screen.frame, display: true)
            if !panel.isVisible { panel.orderFrontRegardless() }
            panel.allowsKey = true
            panel.makeKey()
            panel.makeFirstResponder(ringView)
            NSApp.activate(ignoringOtherApps: true)
            nowPlaying.hovering = false
            NSCursor.setHiddenUntilMouseMoves(true)
            // Switching to another app (⌘-Tab, Mission Control) leaves full screen, so nothing gets stuck behind it.
            resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
                self?.setFullScreen(false)
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if e.keyCode == 53 || (e.charactersIgnoringModifiers == "f" && mods == [.control, .command]) {
                    self?.setFullScreen(false); return nil
                }
                return e
            }
        } else {
            if let o = resignObserver { NotificationCenter.default.removeObserver(o) }
            if let m = keyMonitor { NSEvent.removeMonitor(m) }
            resignObserver = nil; keyMonitor = nil
            hoverTimer?.invalidate()
            let frame = windowedFrame!
            windowedFrame = nil
            panel.allowsKey = false
            panel.resignKey()
            panel.level = .floating
            panel.backgroundColor = .clear
            panel.isMovable = true
            panel.ignoresMouseEvents = windowedClickThrough
            panel.setFrame(frame, display: true)
            nowPlaying.hovering = false
            NSCursor.unhide()
        }
        rebuildMenu()
    }

    /// In full screen, moving the mouse shows the hover-only parts for a few seconds, then hides them and the cursor.
    private func fullScreenMouseMoved() {
        guard isFullScreen else { return }
        nowPlaying.hovering = true
        hoverTimer?.invalidate()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            self?.nowPlaying.hovering = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    /// A labelled slider row for the menu.
    private func sliderItem(_ title: String, endLabel: String, value: CGFloat, action: Selector) -> NSMenuItem {
        let item = NSMenuItem()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 44))
        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: 20, y: 24, width: 200, height: 16)
        let slider = NSSlider(value: Double(value), minValue: 0, maxValue: 1, target: self, action: action)
        slider.isContinuous = true
        slider.frame = NSRect(x: 18, y: 2, width: 204, height: 20)
        let end = NSTextField(labelWithString: endLabel)
        end.font = .systemFont(ofSize: 9)
        end.textColor = .tertiaryLabelColor
        end.sizeToFit()
        end.setFrameOrigin(NSPoint(x: 222 - end.frame.width, y: 25))
        container.addSubview(label)
        container.addSubview(end)
        container.addSubview(slider)
        item.view = container
        return item
    }

    @objc private func brightnessChanged(_ sender: NSSlider) {
        ringView.brightness = CGFloat(sender.doubleValue)
        defaults.set(sender.doubleValue, forKey: "brightness")
    }

    @objc private func fillOpacityChanged(_ sender: NSSlider) {
        ringView.fillOpacity = CGFloat(sender.doubleValue)
        defaults.set(sender.doubleValue, forKey: "fillOpacity")
    }

    @objc private func intensityChanged(_ sender: NSSlider) {
        ringView.intensity = CGFloat(sender.doubleValue)
        defaults.set(sender.doubleValue, forKey: "intensity")
    }

    @objc private func pickChannels(_ sender: NSMenuItem) {
        ringView.channelMode = sender.tag == 0 ? .mono : .stereo
        defaults.set(ringView.channelMode.rawValue, forKey: "channels")
        rebuildMenu()
    }

    @objc private func pickFill(_ sender: NSMenuItem) {
        ringView.fillStyle = [FillStyle.none, .solid, .blackHole, .mirror][sender.tag]
        defaults.set(ringView.fillStyle.rawValue, forKey: "fillStyle")
        rebuildMenu()
    }

    @objc private func pickSensitivity(_ sender: NSMenuItem) {
        analyzer.sensitivity = sensitivities[sender.tag].1
        defaults.set(Double(analyzer.sensitivity), forKey: "sensitivity")
        rebuildMenu()
    }

    private let displayModes: [DisplayMode] = [.off, .hover, .always]

    @objc private func pickInfo(_ sender: NSMenuItem) {
        nowPlaying.infoMode = displayModes[sender.tag]
        defaults.set(nowPlaying.infoMode.rawValue, forKey: "infoMode")
        rebuildMenu()
    }

    @objc private func pickArt(_ sender: NSMenuItem) {
        nowPlaying.artMode = displayModes[sender.tag]
        defaults.set(nowPlaying.artMode.rawValue, forKey: "artMode")
        rebuildMenu()
    }

    @objc private func pickControls(_ sender: NSMenuItem) {
        nowPlaying.controls = displayModes[sender.tag]
        defaults.set(nowPlaying.controls.rawValue, forKey: "controls")
        rebuildMenu()
    }

    // MARK: - Colors

    private func applyColorChoice() {
        if colorChoice.hasPrefix("reactive:"), let style = ReactiveStyle(rawValue: String(colorChoice.dropFirst(9))) {
            ringView.ringColor = .reactive(style)
        } else if colorChoice == "custom" {
            ringView.ringColor = .solid(customColor)
        } else if let c = solidColors.first(where: { "solid:" + $0.0 == colorChoice })?.1 {
            ringView.ringColor = .solid(c)
        } else {
            colorChoice = "reactive:rainbow"
            ringView.ringColor = .reactive(.rainbow)
        }
    }

    private func colorMenu() -> NSMenuItem {
        let parent = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        let m = NSMenu()
        func add(_ title: String, _ choice: String, swatch: NSColor? = nil, tip: String? = nil) {
            let item = NSMenuItem(title: title, action: #selector(pickColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice
            item.state = choice == colorChoice ? .on : .off
            item.toolTip = tip
            if let swatch { item.image = Self.swatch(swatch) }
            m.addItem(item)
        }
        m.addItem(.sectionHeader(title: "Reactive"))
        let tips: [ReactiveStyle: String] = [
            .rainbow: "Hue drifts around the color wheel, faster when the music is busy.",
            .spectrum: "Bass red → treble violet; loud frequencies glow brighter.",
            .heat: "Quiet is deep blue, loud goes red → orange → white.",
            .pulse: "Each beat jumps to a new color with a white flash.",
            .albumArt: "Colors from the current album cover in Spotify or Apple Music (needs Song Info or Album Art enabled).",
        ]
        for style in ReactiveStyle.allCases { add(style.title, "reactive:" + style.rawValue, tip: tips[style]) }
        m.addItem(.separator())
        m.addItem(.sectionHeader(title: "Solid"))
        for (name, c) in solidColors { add(name, "solid:" + name, swatch: c) }
        m.addItem(.separator())
        add("Custom…", "custom", swatch: customColor)
        parent.submenu = m
        return parent
    }

    private static func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
            c.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    @objc private func pickColor(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? String else { return }
        colorChoice = choice
        defaults.set(choice, forKey: "colorChoice")
        applyColorChoice()
        rebuildMenu()
        if choice == "custom" { showColorPanel() }
    }

    private func showColorPanel() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = customColor
        panel.setTarget(self)
        panel.setAction(#selector(customColorChanged(_:)))
        panel.isContinuous = true
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
    }

    @objc private func customColorChanged(_ sender: NSColorPanel) {
        customColor = sender.color.usingColorSpace(.sRGB) ?? sender.color
        defaults.set(customColor.hexString, forKey: "customColor")
        if colorChoice == "custom" { ringView.ringColor = .solid(customColor) }
        rebuildMenu()  // refresh the Custom… swatch
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

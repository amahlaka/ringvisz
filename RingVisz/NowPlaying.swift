import AppKit
import Combine

/// When a piece of the center display is shown.
enum DisplayMode: String, CaseIterable {
    case off, hover, always
    func visible(hovering: Bool) -> Bool { self == .always || (self == .hover && hovering) }
}

/// Spotify now-playing state and controls, via Spotify's AppleScript interface.
/// Only talks to Spotify while it is already running (scripting it never launches it).
final class NowPlayingModel: ObservableObject {
    static let spotifyBundleID = "com.spotify.client"

    // What to show (user settings)
    @Published var infoMode: DisplayMode = .always { didSet { settingsChanged() } }
    @Published var artMode: DisplayMode = .always { didSet { settingsChanged() } }
    @Published var controls: DisplayMode = .hover { didSet { settingsChanged() } }
    @Published var hovering = false

    // Spotify state
    @Published private(set) var running = false
    @Published private(set) var state = "stopped"   // playing / paused / stopped
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var album = ""
    @Published private(set) var duration: Double = 0  // seconds
    @Published private(set) var position: Double = 0  // seconds, at `positionDate`
    @Published private(set) var positionDate = Date()
    @Published private(set) var artwork: NSImage?
    @Published private(set) var problem: String?

    var isPlaying: Bool { state == "playing" }
    var hasTrack: Bool { running && state != "stopped" && !title.isEmpty }
    var wantsAnything: Bool { infoMode != .off || artMode != .off || controls != .off }
    var infoVisible: Bool { infoMode.visible(hovering: hovering) }
    var artVisible: Bool { artMode.visible(hovering: hovering) }
    var controlsVisible: Bool { controls.visible(hovering: hovering) }

    func currentPosition(at date: Date) -> Double {
        let p = position + (isPlaying ? date.timeIntervalSince(positionDate) : 0)
        return min(max(0, p), duration > 0 ? duration : p)
    }

    private var timer: Timer?
    private var artworkURL: String?
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var inFlight = false
    private let scriptQueue = DispatchQueue(label: "ringvisz.spotify-script")

    private lazy var pollScript: NSAppleScript? = {
        let s = NSAppleScript(source: """
        tell application id "\(Self.spotifyBundleID)"
            set s to player state as string
            if s is "stopped" then return {s}
            set t to current track
            return {s, name of t, artist of t, album of t, duration of t, player position, artwork url of t}
        end tell
        """)
        s?.compileAndReturnError(nil)
        return s
    }()

    func start() {
        started = true
        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: .init("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func settingsChanged() {
        if started && wantsAnything { refresh() }
    }

    private struct Snapshot {
        var state = "stopped", title = "", artist = "", album = ""
        var duration = 0.0, position = 0.0, artworkURL: String?
        var errorCode: Int?
    }

    /// AppleScript calls run on their own serial queue: they can block (Spotify busy, or macOS
    /// waiting on the Automation permission prompt) and must never stall the UI.
    func refresh() {
        running = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.spotifyBundleID).isEmpty
        guard running, wantsAnything else {
            if !running { state = "stopped"; title = "" }
            return
        }
        guard !inFlight else { return }
        inFlight = true
        scriptQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.query()
            DispatchQueue.main.async {
                self.inFlight = false
                self.apply(snap)
            }
        }
    }

    private func query() -> Snapshot {
        var snap = Snapshot()
        guard let script = pollScript else { return snap }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        if let err {
            snap.errorCode = err[NSAppleScript.errorNumber] as? Int ?? -1
            return snap
        }
        snap.state = result.atIndex(1)?.stringValue ?? "stopped"
        guard snap.state != "stopped", result.numberOfItems >= 7 else { return snap }
        snap.title = result.atIndex(2)?.stringValue ?? ""
        snap.artist = result.atIndex(3)?.stringValue ?? ""
        snap.album = result.atIndex(4)?.stringValue ?? ""
        snap.duration = (result.atIndex(5)?.doubleValue ?? 0) / 1000
        snap.position = result.atIndex(6)?.doubleValue ?? 0
        snap.artworkURL = result.atIndex(7)?.stringValue
        return snap
    }

    private func apply(_ snap: Snapshot) {
        if let code = snap.errorCode {
            NSLog("RingVisz Spotify script error %d", code)
            problem = code == -1743
                ? "Allow RingVisz to control Spotify in System Settings › Privacy & Security › Automation"
                : nil
            return
        }
        problem = nil
        state = snap.state
        guard state != "stopped" else { return }
        if snap.title != title {
            title = snap.title
            if ProcessInfo.processInfo.environment["RINGVISZ_DEBUG"] != nil { NSLog("RingVisz now playing: %@", title) }
        }
        artist = snap.artist
        album = snap.album
        duration = snap.duration
        position = snap.position
        positionDate = Date()
        loadArtwork(snap.artworkURL)
    }

    private func loadArtwork(_ urlString: String?) {
        guard urlString != artworkURL else { return }
        artworkURL = urlString
        guard let urlString, let url = URL(string: urlString) else { artwork = nil; return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let img = data.flatMap(NSImage.init(data:))
            DispatchQueue.main.async {
                guard let self, self.artworkURL == urlString else { return }
                self.artwork = img
            }
        }.resume()
    }

    // MARK: - Controls

    func playPause() { command("playpause") }
    func next() { command("next track") }
    func previous() { command("previous track") }
    func seek(to seconds: Double) {
        command("set player position to \(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), seconds))")
    }

    private func command(_ cmd: String) {
        guard running else { return }
        let src = "tell application id \"\(Self.spotifyBundleID)\" to \(cmd)"
        scriptQueue.async { [weak self] in
            var err: NSDictionary?
            NSAppleScript(source: src)?.executeAndReturnError(&err)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.refresh() }
        }
    }
}

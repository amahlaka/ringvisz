import AppKit
import Combine

/// When a piece of the center display is shown.
enum DisplayMode: String, CaseIterable {
    case off, hover, always
    func visible(hovering: Bool) -> Bool { self == .always || (self == .hover && hovering) }
}

/// A music player RingVisz can read now-playing info from and control over Apple Events.
enum Player: String, CaseIterable {
    case spotify, music

    var bundleID: String {
        switch self {
        case .spotify: return "com.spotify.client"
        case .music: return "com.apple.Music"
        }
    }

    var name: String {
        switch self {
        case .spotify: return "Spotify"
        case .music: return "Music"
        }
    }

    /// Distributed notification the player posts when the track or play state changes.
    var changeNotification: String {
        switch self {
        case .spotify: return "com.spotify.client.PlaybackStateChanged"
        case .music: return "com.apple.Music.playerInfo"
        }
    }

    init?(bundleID: String) {
        guard let p = Player.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        self = p
    }

    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    /// Returns {state} or {state, name, artist, album, duration (s), position (s), artwork URL or ""}.
    fileprivate var pollSource: String {
        switch self {
        case .spotify:
            return """
            tell application id "com.spotify.client"
                set s to player state as string
                if s is "stopped" then return {s}
                set t to current track
                return {s, name of t, artist of t, album of t, (duration of t) / 1000, player position, artwork url of t}
            end tell
            """
        case .music:
            return """
            tell application id "com.apple.Music"
                set s to player state as string
                if s is "stopped" then return {s}
                set t to current track
                return {s, name of t, artist of t, album of t, duration of t, player position, ""}
            end tell
            """
        }
    }
}

/// Now-playing state and controls for Spotify or Apple Music, via their AppleScript interfaces.
/// Only talks to a player while it is already running (scripting it never launches it).
final class NowPlayingModel: ObservableObject {
    // What to show (user settings)
    @Published var infoMode: DisplayMode = .always { didSet { settingsChanged() } }
    @Published var artMode: DisplayMode = .always { didSet { settingsChanged() } }
    @Published var controls: DisplayMode = .hover { didSet { settingsChanged() } }
    @Published var hovering = false
    /// Follow only this player (when the audio source is that app); nil picks whichever is playing.
    var pinnedPlayer: Player? { didSet { if pinnedPlayer != oldValue { settingsChanged() } } }

    // Player state
    @Published private(set) var player: Player?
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
    private var artworkKey: String?
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var inFlight = false
    private let scriptQueue = DispatchQueue(label: "ringvisz.player-script")
    private var pollScripts: [Player: NSAppleScript] = [:]   // used only on scriptQueue

    func start() {
        started = true
        let dnc = DistributedNotificationCenter.default()
        for p in Player.allCases {
            observers.append(dnc.addObserver(forName: .init(p.changeNotification), object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    #if DEBUG
    /// Screenshot aid: show a made-up track instead of asking the players (RINGVISZ_DEMO=1).
    private var demo = false

    func showDemoTrack(title: String, artist: String, album: String, duration: Double, position: Double, artwork: NSImage) {
        demo = true
        player = .music
        running = true
        problem = nil
        state = "playing"
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
        positionDate = Date()
        artworkKey = "demo"
        self.artwork = artwork
    }
    #endif

    private func settingsChanged() {
        if started && wantsAnything { refresh() }
    }

    private struct Snapshot {
        var player: Player
        var state = "stopped", title = "", artist = "", album = ""
        var duration = 0.0, position = 0.0, artworkURL: String?
        var errorCode: Int?
    }

    /// AppleScript calls run on their own serial queue: they can block (player busy, or macOS
    /// waiting on the Automation permission prompt) and must never stall the UI.
    func refresh() {
        #if DEBUG
        if demo { return }
        #endif
        let candidates = (pinnedPlayer.map { [$0] } ?? Player.allCases).filter(\.isRunning)
        running = !candidates.isEmpty
        guard running, wantsAnything else {
            if !running { state = "stopped"; title = ""; player = nil; problem = nil; setArtwork(key: nil, nil) }
            return
        }
        guard !inFlight else { return }
        inFlight = true
        let previous = player
        scriptQueue.async { [weak self] in
            guard let self else { return }
            let snaps = candidates.map { self.query($0) }
            // Prefer a playing player, then the one already shown, then any with a track.
            let pick = snaps.first { $0.state == "playing" }
                ?? snaps.first { $0.player == previous && $0.errorCode == nil && $0.state != "stopped" }
                ?? snaps.first { $0.errorCode == nil && $0.state != "stopped" }
                ?? snaps.first { $0.errorCode != nil }
                ?? snaps[0]
            DispatchQueue.main.async {
                self.inFlight = false
                self.apply(pick)
            }
        }
    }

    private func query(_ player: Player) -> Snapshot {
        var snap = Snapshot(player: player)
        if pollScripts[player] == nil {
            let s = NSAppleScript(source: player.pollSource)
            s?.compileAndReturnError(nil)
            pollScripts[player] = s
        }
        guard let script = pollScripts[player] else { return snap }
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
        snap.duration = result.atIndex(5)?.doubleValue ?? 0
        snap.position = result.atIndex(6)?.doubleValue ?? 0
        snap.artworkURL = result.atIndex(7)?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        return snap
    }

    private func apply(_ snap: Snapshot) {
        #if DEBUG
        if demo { return }
        #endif
        player = snap.player
        if let code = snap.errorCode {
            NSLog("RingVisz %@ script error %d", snap.player.name, code)
            problem = code == -1743
                ? "Allow RingVisz to control \(snap.player.name) in System Settings › Privacy & Security › Automation"
                : nil
            return
        }
        problem = nil
        state = snap.state
        guard state != "stopped" else { return }
        if snap.title != title {
            title = snap.title
            if ProcessInfo.processInfo.environment["RINGVISZ_DEBUG"] != nil {
                NSLog("RingVisz now playing (%@): %@", snap.player.name, title)
            }
        }
        artist = snap.artist
        album = snap.album
        duration = snap.duration
        position = snap.position
        positionDate = Date()
        loadArtwork(snap)
    }

    private func setArtwork(key: String?, _ image: NSImage?) {
        artworkKey = key
        if artwork !== image { artwork = image }
    }

    private func loadArtwork(_ snap: Snapshot) {
        switch snap.player {
        case .spotify:
            // Spotify gives a URL to its cover image.
            let key = snap.artworkURL
            guard key != artworkKey else { return }
            artworkKey = key
            guard let key, let url = URL(string: key) else { artwork = nil; return }
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                let img = data.flatMap(NSImage.init(data:))
                DispatchQueue.main.async {
                    guard let self, self.artworkKey == key else { return }
                    self.artwork = img
                }
            }.resume()
        case .music:
            // Music hands over the image data itself; fetch it once per track.
            let key = "music|\(snap.title)|\(snap.artist)|\(snap.album)"
            guard key != artworkKey else { return }
            artworkKey = key
            scriptQueue.async { [weak self] in
                var err: NSDictionary?
                let src = "tell application id \"\(Player.music.bundleID)\" to get raw data of artwork 1 of current track"
                let data = NSAppleScript(source: src)?.executeAndReturnError(&err).data
                let img = err == nil ? NSImage(data: data ?? Data()) : nil
                DispatchQueue.main.async {
                    guard let self, self.artworkKey == key else { return }
                    self.artwork = img
                }
            }
        }
    }

    // MARK: - Controls

    func playPause() { command("playpause") }
    func next() { command("next track") }
    func previous() { command("previous track") }
    func seek(to seconds: Double) {
        command("set player position to \(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), seconds))")
    }

    private func command(_ cmd: String) {
        #if DEBUG
        if demo { return }
        #endif
        guard running, let player, player.isRunning else { return }
        let src = "tell application id \"\(player.bundleID)\" to \(cmd)"
        scriptQueue.async { [weak self] in
            var err: NSDictionary?
            NSAppleScript(source: src)?.executeAndReturnError(&err)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.refresh() }
        }
    }
}

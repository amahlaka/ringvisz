import AudioToolbox
import AVFoundation
import AppKit
import CoreAudio
import Darwin
import Foundation
import os

/// Lock-protected stereo sample ring buffer, written from the real-time audio thread.
final class SampleBuffer {
    private var left: [Float]
    private var right: [Float]
    private var writeIndex = 0
    private let lock = OSAllocatedUnfairLock()
    let capacity: Int

    init(capacity: Int = 16384) {
        self.capacity = capacity
        left = [Float](repeating: 0, count: capacity)
        right = left
    }

    /// Writes `count` frames. `l`/`r` point at the first sample of each channel and advance by `stride`
    /// (for mono sources pass the same pointer for both).
    func write(left l: UnsafePointer<Float>, right r: UnsafePointer<Float>, count: Int, stride: Int) {
        lock.lock()
        for i in 0..<count {
            left[writeIndex] = l[i * stride]
            right[writeIndex] = r[i * stride]
            writeIndex = (writeIndex + 1) % capacity
        }
        lock.unlock()
    }

    /// Copies the most recent `count` frames of each channel, oldest first.
    func latest(_ count: Int, left outL: inout [Float], right outR: inout [Float]) {
        lock.lock()
        var idx = (writeIndex - count + capacity) % capacity
        for i in 0..<count {
            outL[i] = left[idx]
            outR[i] = right[idx]
            idx = (idx + 1) % capacity
        }
        lock.unlock()
    }

    func clear() {
        lock.lock()
        for i in 0..<capacity { left[i] = 0; right[i] = 0 }
        lock.unlock()
    }
}

/// Where the visualizer gets its audio.
enum CaptureSource: Equatable {
    /// One app's output (all of its processes, helpers included), by the app's bundle ID.
    case app(String)
    /// Everything playing on the Mac.
    case system
    /// An input device (microphone, line-in, audio interface), by device UID.
    case input(String)

    static let spotify = CaptureSource.app(Player.spotify.bundleID)
    static let appleMusic = CaptureSource.app(Player.music.bundleID)

    /// The music player this source belongs to, if any.
    var player: Player? { if case .app(let bid) = self { return Player(bundleID: bid) } else { return nil } }

    init?(storage: String) {
        if storage == "system" { self = .system }
        else if storage == "spotify" { self = .spotify }  // older versions stored this
        else if storage.hasPrefix("app:") { self = .app(String(storage.dropFirst(4))) }
        else if storage.hasPrefix("input:") { self = .input(String(storage.dropFirst(6))) }
        else { return nil }
    }

    var storage: String {
        switch self {
        case .app(let id): return "app:" + id
        case .system: return "system"
        case .input(let uid): return "input:" + uid
        }
    }
}

struct AudioApp {
    let bundleID: String
    let name: String
    let isPlaying: Bool
}

struct InputDevice {
    let uid: String
    let name: String
    let isBluetooth: Bool
}

/// Captures audio without touching what you hear:
/// - apps / system audio use a Core Audio process tap (macOS 14.4+), a read-only copy of the output;
/// - inputs are read directly from the device.
/// No virtual devices, no rerouting, no resampling of the signal going to your headphones.
final class AudioTap {
    let buffer = SampleBuffer()
    private(set) var sampleRate: Double = 48000
    var source: CaptureSource = .spotify { didSet { if source != oldValue { rebuild() } } }
    var onStatus: ((String) -> Void)?

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioDeviceID = AudioObjectID(kAudioObjectUnknown)   // device the IOProc runs on
    private var procID: AudioDeviceIOProcID?
    private var tappedProcesses: [AudioObjectID] = []
    private var tappedOutputUID: String?
    private var pollTimer: Timer?
    private let ioQueue = DispatchQueue(label: "ringvisz.audio", qos: .userInteractive)

    private var isCapturing: Bool { procID != nil }

    func start() {
        rebuild()
        // Apps' audio processes come and go, and devices change; re-check periodically.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshIfNeeded()
        }
    }

    func stop() {
        pollTimer?.invalidate()
        teardown()
    }

    private func refreshIfNeeded() {
        switch source {
        case .app(let bid):
            let procs = Self.processes(forApp: bid)
            if procs != tappedProcesses || Self.defaultOutputUID() != tappedOutputUID || (!isCapturing && !procs.isEmpty) {
                rebuild()
            }
        case .system:
            if Self.defaultOutputUID() != tappedOutputUID || !isCapturing { rebuild() }
        case .input(let uid):
            let present = Self.deviceID(forUID: uid) != nil
            if present != isCapturing { rebuild() }
        }
    }

    private func rebuild() {
        teardown()
        buffer.clear()
        tappedProcesses = []
        tappedOutputUID = Self.defaultOutputUID()

        switch source {
        case .app(let bid):
            let procs = Self.processes(forApp: bid)
            tappedProcesses = procs
            let name = Self.appName(bid)
            guard !procs.isEmpty else { onStatus?("Waiting for \(name) to play…"); return }
            let desc = CATapDescription(stereoMixdownOfProcesses: procs)
            startTap(desc, label: "Listening to \(name)")
        case .system:
            startTap(CATapDescription(stereoGlobalTapButExcludeProcesses: []), label: "Listening to all system audio")
        case .input(let uid):
            startInput(uid: uid)
        }
    }

    // MARK: - Output tap (apps / system)

    private func startTap(_ desc: CATapDescription, label: String) {
        guard let outputUID = tappedOutputUID else { onStatus?("No output device"); return }
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        desc.name = "RingVisz Tap"

        var newTap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &newTap)
        guard err == noErr else {
            onStatus?("Can’t capture audio (\(err)). Allow RingVisz under System Settings › Privacy & Security › Screen & System Audio Recording.")
            return
        }
        tapID = newTap

        var fmt = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = Self.address(kAudioTapPropertyFormat)
        if AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &fmt) == noErr, fmt.mSampleRate > 0 {
            sampleRate = fmt.mSampleRate
        }

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: Self.aggregateName,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        var newAgg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAgg)
        guard err == noErr else {
            onStatus?("Aggregate device failed (\(err))")
            teardown()
            return
        }
        aggregateID = newAgg
        startIO(on: aggregateID, label: label)
    }

    // MARK: - Input device

    private func startInput(uid: String) {
        let name = Self.inputDevices().first { $0.uid == uid }?.name ?? "input"
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            onStatus?("Waiting for microphone permission…")
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async { self?.rebuild() }
            }
            return
        case .denied, .restricted:
            onStatus?("Allow RingVisz under System Settings › Privacy & Security › Microphone")
            return
        default:
            break
        }
        guard let dev = Self.deviceID(forUID: uid) else { onStatus?("\(name) is not connected"); return }
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = Self.address(kAudioDevicePropertyNominalSampleRate)
        if AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &rate) == noErr, rate > 0 { sampleRate = rate }
        startIO(on: dev, label: "Listening to \(name)")
    }

    // MARK: - IO

    private func startIO(on device: AudioObjectID, label: String) {
        let buf = buffer
        var err = AudioDeviceCreateIOProcIDWithBlock(&procID, device, ioQueue) { _, inData, _, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            guard abl.count > 0 else { return }
            // HAL buffers are Float32. Interleaved: one buffer, channels side by side.
            // Non-interleaved: one buffer per channel. Mono sources feed both sides.
            let b = abl[0]
            guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { return }
            let ch = max(1, Int(b.mNumberChannels))
            let frames = Int(b.mDataByteSize) / (MemoryLayout<Float>.size * ch)
            if ch >= 2 {
                buf.write(left: p, right: p + 1, count: frames, stride: ch)
            } else if abl.count >= 2, let p2 = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                buf.write(left: p, right: p2, count: min(frames, Int(abl[1].mDataByteSize) / MemoryLayout<Float>.size), stride: 1)
            } else {
                buf.write(left: p, right: p, count: frames, stride: 1)
            }
        }
        guard err == noErr else {
            procID = nil
            onStatus?("IOProc failed (\(err))")
            teardown()
            return
        }
        ioDeviceID = device
        err = AudioDeviceStart(device, procID)
        guard err == noErr else {
            onStatus?("Start failed (\(err))")
            teardown()
            return
        }
        onStatus?(label)
    }

    private func teardown() {
        if ioDeviceID != kAudioObjectUnknown, let procID {
            AudioDeviceStop(ioDeviceID, procID)
            AudioDeviceDestroyIOProcID(ioDeviceID, procID)
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        ioDeviceID = AudioObjectID(kAudioObjectUnknown)
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: - Discovery

    /// Apps that currently have audio processes registered with Core Audio, helpers folded
    /// into their parent app (e.g. "Spotify Helper" → Spotify, "Google Chrome Helper" → Chrome).
    static func audioApps() -> [AudioApp] {
        var byID: [String: (name: String, playing: Bool)] = [:]
        let me = Bundle.main.bundleIdentifier
        for obj in processObjectList() {
            guard let app = owningApp(of: obj), app.bundleID != me else { continue }
            let playing = boolProperty(obj, kAudioProcessPropertyIsRunningOutput)
            let prev = byID[app.bundleID]
            byID[app.bundleID] = (app.name, (prev?.playing ?? false) || playing)
        }
        // Only real apps (ones with a Dock presence), not background agents like Control Center.
        let regular = Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier))
        return byID.filter { regular.contains($0.key) }.map { AudioApp(bundleID: $0.key, name: $0.value.name, isPlaying: $0.value.playing) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func processes(forApp bundleID: String) -> [AudioObjectID] {
        processObjectList().filter { owningApp(of: $0)?.bundleID == bundleID }.sorted()
    }

    static func appName(_ bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }

    /// The outermost .app bundle containing the process's executable.
    private static func owningApp(of obj: AudioObjectID) -> (bundleID: String, name: String)? {
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        var addr = address(kAudioProcessPropertyPID)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &pid) == noErr, pid > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
            let path = String(cString: buf)
            if let r = path.range(of: ".app/") {
                let appPath = String(path[..<r.lowerBound]) + ".app"
                if let bid = Bundle(path: appPath)?.bundleIdentifier {
                    let name = FileManager.default.displayName(atPath: appPath).replacingOccurrences(of: ".app", with: "")
                    return (bid, name)
                }
            }
        }
        return owningAppByBundleID(of: obj, pid: pid)
    }

    /// Fallback when the executable path can't be read (e.g. inside the App Sandbox): match the
    /// process's bundle ID ("com.spotify.client.helper") to a running app ("com.spotify.client").
    private static func owningAppByBundleID(of obj: AudioObjectID, pid: pid_t) -> (bundleID: String, name: String)? {
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
           let bid = app.bundleIdentifier {
            return (bid, app.localizedName ?? appName(bid))
        }
        guard let procID = stringProperty(obj, kAudioProcessPropertyBundleID), !procID.isEmpty else { return nil }
        let match = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (String, String)? in
                guard let bid = app.bundleIdentifier, procID == bid || procID.hasPrefix(bid + ".") else { return nil }
                return (bid, app.localizedName ?? appName(bid))
            }
            .max { $0.0.count < $1.0.count }
        return match.map { (bundleID: $0.0, name: $0.1) }
    }

    static let aggregateName = "RingVisz Aggregate"

    static func inputDevices() -> [InputDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { dev in
            var sAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                   mScope: kAudioObjectPropertyScopeInput,
                                                   mElement: kAudioObjectPropertyElementMain)
            var sSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(dev, &sAddr, 0, nil, &sSize) == noErr, sSize > 0,
                  let uid = stringProperty(dev, kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(dev, kAudioObjectPropertyName),
                  name != Self.aggregateName else { return nil }  // our own capture device
            var transport: UInt32 = 0
            var tSize = UInt32(MemoryLayout<UInt32>.size)
            var tAddr = address(kAudioDevicePropertyTransportType)
            AudioObjectGetPropertyData(dev, &tAddr, 0, nil, &tSize, &transport)
            let bt = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
            return InputDevice(uid: uid, name: name, isBluetooth: bt)
        }
    }

    static func deviceID(forUID uid: String) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var dev = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = withUnsafeMutablePointer(to: &cfUID) { qual in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                       UInt32(MemoryLayout<CFString>.size), qual, &size, &dev)
        }
        return err == noErr && dev != kAudioObjectUnknown ? dev : nil
    }

    // MARK: - Core Audio helpers

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func processObjectList() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func defaultOutputUID() -> String? {
        var addr = address(kAudioHardwarePropertyDefaultSystemOutputDevice)
        var dev = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return nil }
        return stringProperty(dev, kAudioDevicePropertyDeviceUID)
    }

    static func boolProperty(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var addr = address(selector)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &v) == noErr && v != 0
    }

    static func stringProperty(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &ref) == noErr else { return nil }
        return ref?.takeRetainedValue() as String?
    }
}

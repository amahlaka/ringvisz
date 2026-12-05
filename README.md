# RingVisz

A floating, transparent ring that changes shape with Spotify's audio spectrum (macOS 14.4+).

Audio is captured with a **Core Audio process tap** on Spotify's own processes. The tap only reads a copy of the audio.
Your output device, sample rate and signal path stay the same: no virtual devices, no loopback drivers.

## Build & run

Open `RingVisz.xcodeproj` in Xcode and press Run. Or from the command line:

```bash
./build.sh
open build/RingVisz.app
```

The first time it runs, macOS asks for **System Audio Recording** permission. You can also allow it under
System Settings › Privacy & Security › Screen & System Audio Recording.

## Project layout

- `RingVisz/`: all sources, `Info.plist`, `RingVisz.entitlements` and `Assets.xcassets` (app icon). It is a
  synchronized folder, so new files you add there join the target automatically.
- The app is sandboxed with hardened runtime. Entitlements: outgoing network (album art), audio input (input devices
  as a source) and Apple Events to Spotify (`temporary-exception.apple-events`; mention it in App Review notes).

## Before submitting to the App Store

1. Set your **Team** under Signing & Capabilities.
2. Change the bundle ID from `local.ringvisz` to one you own (for example `com.yourname.RingVisz`) and register it.
   Saved settings and privacy permissions are per bundle ID, so they reset once.
3. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` for each upload.
4. Product › Archive, then Distribute App › App Store Connect.

## Use

- Drag the ring to move it. Scroll over it to resize.
- Menu bar icon (dashed circle): set the audio source (Spotify only or all system audio), size, sensitivity and color,
  turn click-through on or off, or quit.
- Debug: turn on the `RINGVISZ_DEBUG` variable in the scheme (Edit Scheme › Run › Arguments) to log band levels.

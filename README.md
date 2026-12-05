# RingVisz

A floating, transparent ring that changes shape with the audio spectrum of Spotify, Apple Music or any other app (macOS 14.4+).

Audio is captured with a **Core Audio process tap** on the chosen app's own processes. The tap only reads a copy of the audio.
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
  as a source) and Apple Events to Spotify and Music (`temporary-exception.apple-events`). See [docs/AppStore.md](docs/AppStore.md) for
  the listing, privacy answers and App Review notes.

## Before submitting to the App Store

1. Team and bundle ID (`com.bololoo.ringvisz`) are set in the project. Register the ID in App Store Connect.
2. Turn on GitHub Pages (Settings › Pages › `main` / `/docs`) so the privacy policy is live at
   https://amahlaka.github.io/ringvisz/privacy.html, then fill in the listing from [docs/AppStore.md](docs/AppStore.md).
3. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` for each upload.
4. Product › Archive, then Distribute App › App Store Connect.

## Use

- Drag the ring to move it. Scroll over it to resize.
- Size › Extra Large puts a big ring in the middle of the screen. **Full Screen** (⌃⌘F) fills the screen with black
  behind the biggest ring that fits. Move the mouse to show the controls. Esc, a double-click, ⌃⌘F or switching apps leaves it.
- Menu bar icon (dashed circle): set the audio source (Spotify, Apple Music, any app, all system audio or an input), size, sensitivity and color,
  turn click-through on or off, or quit.
- Debug: turn on the `RINGVISZ_DEBUG` variable in the scheme (Edit Scheme › Run › Arguments) to log band levels.

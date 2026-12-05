# RingVisz

A floating, transparent ring that changes shape with Spotify's audio spectrum (macOS 14.4+).

Audio is captured with a **Core Audio process tap** on Spotify's own processes. The tap only reads a copy of the audio.
Your output device, sample rate and signal path stay the same: no virtual devices, no loopback drivers.

## Build & run

```bash
./build.sh
open build/RingVisz.app
```

The first time it runs, macOS asks for **System Audio Recording** permission. You can also allow it under
System Settings › Privacy & Security › Screen & System Audio Recording.

## Use

- Drag the ring to move it. Scroll over it to resize.
- Menu bar icon (dashed circle): set the audio source (Spotify only or all system audio), size, sensitivity and color,
  turn click-through on or off, or quit.
- Debug: `RINGVISZ_DEBUG=1 build/RingVisz.app/Contents/MacOS/RingVisz` logs band levels.

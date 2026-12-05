# App Store submission notes

Drafts for App Store Connect, and the compliance review behind them. Update this when the features or
permissions change.

## Listing

**Name:** RingVisz (check that it's available in App Store Connect)
**Subtitle (30 chars max):** Floating music visualizer ring
**Category:** Music (secondary: Entertainment)
**Keywords (100 chars max):** visualizer,audio,spectrum,music,ring,equalizer,desktop,overlay,menu bar,stereo,waveform

**Description:**

> RingVisz puts a glowing ring on your desktop that changes shape with the music you're playing. It floats above your
> other windows, stays out of the way, and lives in the menu bar.
>
> • Works with Spotify, Apple Music, any other app, all system audio or an input device such as a microphone
> • Sound quality stays the same: RingVisz reads a copy of the audio, so it never re-routes your output or changes
>   your headphones' sound
> • Reactive colors: Rainbow Drift, Frequency Spectrum, Heat, Beat Pulse, or colors taken from the current album cover
> • Solid colors or any custom color
> • Fill modes: solid, black hole and infinity mirror
> • Show left and right channels separately
> • Optional song title, album art and playback controls inside the ring, shown always or only on hover
> • Adjust the size, brightness, shape intensity, sensitivity and fill transparency
> • Click-through mode, so the ring never gets in the way
>
> Audio is analyzed live on your Mac. RingVisz doesn't record, save or upload anything.
>
> Spotify is a trademark of Spotify AB. RingVisz isn't affiliated with or endorsed by Spotify.

Leave out the Spotify logo, and Apple logos or product images, in screenshots. A plain track title on the ring is fine.

## Screenshots

Six 2880×1800 JPEGs in `docs/screenshots/`: hero, now playing, infinity mirror, black hole + reactive colors, stereo,
and `6-desktop.jpg`, a full Mac desktop (generated wallpaper, menu bar and notes window) with the ring floating over it.
Regenerate them with `tools/screenshots/make.sh` while music is playing in any app.

The screenshot script runs the Debug build with `RINGVISZ_DEMO=1`. That shows a made-up track ("Neon Drift" by Aurora
Lines) with a generated cover, so no third-party titles or artwork appear. The ring still reacts to whatever is playing.

## App Privacy ("nutrition label")

Answer **Data Not Collected**. The app has no analytics, accounts or tracking. The only network traffic is downloading
Spotify's album cover image from the URL Spotify gives the app, and that sends nothing about the user.

The privacy manifest (`RingVisz/PrivacyInfo.xcprivacy`) matches this: no tracking, no collected data, and the
UserDefaults API listed with reason CA92.1 (the app's own settings).

## Privacy policy

Full page: `docs/privacy.html`, published by GitHub Pages at **https://amahlaka.github.io/ringvisz/privacy.html**
(enable Pages: repo Settings › Pages › Deploy from a branch › `main` / `/docs`). Use
https://amahlaka.github.io/ringvisz/ as the Marketing URL and https://github.com/amahlaka/ringvisz/issues as the Support
URL. Short version:

> RingVisz doesn't collect, store or share any personal data. Audio from the source you choose is analyzed in memory on
> your Mac to draw the visualizer, and is never recorded or sent anywhere. To show song info, RingVisz asks Spotify or
> Apple Music on your Mac for the current track. When Spotify provides an album cover link, RingVisz downloads that
> image directly from Spotify. Your settings are saved only on your Mac. There are no analytics, ads or accounts.

## App Review notes

> RingVisz is a menu bar app (no Dock icon). After launch, a ring appears in the bottom-right corner of the screen.
> Its menu is the dashed-circle icon in the menu bar. Play music in Apple Music or Spotify to see it react.
>
> Permissions:
> • System Audio Recording (NSAudioCaptureUsageDescription): a Core Audio process tap (public API, macOS 14.4+) reads
>   the selected app's output to compute a frequency spectrum. Audio is never stored or transmitted.
> • Microphone (com.apple.security.device.audio-input): only requested when the user picks an input device as the source.
> • Apple Events (com.apple.security.temporary-exception.apple-events for com.spotify.client and com.apple.Music): used
>   to read the current track's title, artist, album, position and artwork, and to send play/pause, next, previous and
>   seek when the user clicks the controls in the ring. Spotify doesn't publish scripting access groups, so
>   com.apple.security.scripting-targets can't be used for it. The app never launches either player and never changes
>   the user's library.
> • Outgoing network (com.apple.security.network.client): downloads the album cover image from the URL Spotify reports.

## Compliance review

| Guideline | Status |
| --- | --- |
| 2.4.5(i) App Sandbox | On, with hardened runtime. |
| 2.4.5 temporary exception entitlements | The Apple Events exception is the main review risk. It's justified in the notes above. If it's rejected, drop the Spotify and Music controls in the App Store build and keep the visualizer. |
| 2.5.1 public APIs only | Process taps, `proc_pidpath` and AppleScript are all public. |
| 4.2 minimum functionality | OK: a full app with settings. |
| 5.1.1(ii) purpose strings | Rewritten to say what is used, why, and that audio isn't recorded or sent. |
| 5.1.1(i) privacy policy | `docs/privacy.html`, served by GitHub Pages. Add the URL in App Store Connect. |
| 5.1.2 data use | Nothing collected. The privacy manifest is included. |
| 5.2.1 / 5.2.2 third-party names | The "Spotify Green" swatch is renamed "Green". Spotify and Apple Music are only named to say it works with them. Add the disclaimer to the description. |
| Export compliance | `ITSAppUsesNonExemptEncryption = NO` (HTTPS only). |

Still to do before submitting: register the bundle ID `com.bololoo.ringvisz`, turn on GitHub Pages and add the privacy URL, and try the archive build on a clean user account to see the permission prompts.

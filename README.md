<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Sound Equalizer icon"></p>

# Sound Equalizer — free, open-source system-wide equalizer for macOS

> If Sound Equalizer is useful to you, please ⭐ **star this repository**. It helps other people find it.

A minimal menu-bar equalizer for Apple Silicon Macs. It applies a 10-band EQ with built-in presets
(Flat, Bass Boost, Vocal, Treble, Spoken Word, MacBook Speakers, Rock, Pop, …) to **all** system audio.

- No kernel extension, no virtual audio driver, no admin password.
- Built on **Core Audio Process Taps** (macOS 14.2+) and a small realtime DSP engine in C.
- Turn it off and audio instantly goes back to the normal, untouched path.
- Lives only in the menu bar (no Dock icon), with an About page and built-in updates from GitHub Releases.
- Small **Sound Inspector**: live post-EQ spectrum and L/R level meters (runs only while the panel is open).
- 26 numbered presets (incl. **Clear Voice** for podcasts and speech), plus Custom.
- **Boost +20%** output level (with a soft limiter instead of hard clipping) and **Spatial Sound** (original mid/side stereo widening).
- Shows the current system volume in the Sound Inspector.
- Keyboard friendly: with the preset box focused, ↑/↓ (or ←/→) switch presets.

> Phase 1 scope: system-wide EQ + presets only. Per-app / per-device volume control is intentionally out of scope.

## Requirements

- macOS **14.2** or later (Sonoma 14.2+, Sequoia, Tahoe)
- Apple Silicon Mac
- Xcode 15.3+ (or the matching Command Line Tools) — `swift --version` should show Swift 5.10 or later

## Build and run

```bash
git clone https://github.com/masoodvahid/free-macos-sound-equalizer.git
cd free-macos-sound-equalizer
./scripts/build-app.sh
open "build/Sound Equalizer.app"
```

Install it permanently (needed for *Launch at login*):

```bash
cp -R "build/Sound Equalizer.app" /Applications/
open "/Applications/Sound Equalizer.app"
```

The first time you switch the EQ on, macOS asks for **System Audio Recording** permission. Allow it.
You can manage it later in *System Settings › Privacy & Security › Screen & System Audio Recording*.

> The build is ad-hoc signed, so macOS may ask for the permission again after each rebuild.
> To avoid that, sign with your own identity:
> `SIGN_ID="Apple Development: Your Name (TEAMID)" ./scripts/build-app.sh`

### Tests

The DSP engine has unit tests (needs full Xcode, not only Command Line Tools):

```bash
swift test
```

### Developing in Xcode

`open Package.swift` opens the project in Xcode. Note that running the raw executable from Xcode
has no `Info.plist`, so the audio permission prompt will not work; use `./scripts/build-app.sh` to test audio.

## Updates and releases

Sound Equalizer checks `releases/latest` of this repository once a day (and on *About › Check for Updates*).
If a newer `vX.Y.Z` release has a `SoundEqualizer.zip` asset, *Install & Relaunch* downloads it, swaps the app
bundle after Sound Equalizer quits (keeping a backup until the swap succeeds) and reopens it.

To publish a release, push a version tag. The GitHub Actions workflow builds and uploads `SoundEqualizer.zip`:

```bash
git tag v0.2.0
git push origin v0.2.0
```

Notes:
- Releases are ad-hoc signed (no paid Apple Developer ID). The first time someone opens a downloaded copy,
  macOS Gatekeeper blocks it: right-click the app › *Open*, or run `xattr -dr com.apple.quarantine "/Applications/Sound Equalizer.app"`.
  In-app updates are not affected.
- Because the signature changes on each release, macOS may ask for the audio permission again after an update.
  Signing and notarizing with a Developer ID removes both issues.

## How it works

```
every app (except Sound Equalizer) ──► global process tap  (original sound muted while tapped)
        └─► private aggregate device = [current output device + tap]
              └─► realtime IOProc (C): tap audio → preamp → 10 peaking filters → output device
```

| Part | File |
|---|---|
| Realtime EQ (RBJ biquads, lock-free parameter hand-over, IOProc) | `Sources/EQDSP/EQDSP.c` |
| Tap + aggregate device lifecycle | `Sources/SoundEqualizer/SystemAudioEQ.swift` |
| Core Audio helpers, device-change listener | `Sources/SoundEqualizer/CoreAudioHelpers.swift` |
| State, presets, persistence | `Sources/SoundEqualizer/EQModel.swift`, `Presets.swift` |
| Menu-bar UI | `Sources/SoundEqualizer/MenuView.swift`, `VerticalSlider.swift`, `AboutView.swift`, `MenuBarIcon.swift` |
| Sound Inspector (FFT spectrum, meters) | `Sources/SoundEqualizer/SoundInspector.swift` |
| Update check / in-place install | `Sources/SoundEqualizer/UpdateChecker.swift`, `.github/workflows/release.yml` |

Design notes:

- **Why taps instead of a virtual driver?** A driver (like BlackHole/eqMac) must be installed into
  `/Library/Audio/Plug-Ins/HAL`, needs admin rights and `coreaudiod` restarts, and becomes the default
  output device. Process taps need none of that and are Apple's supported API since 14.2.
  The trade-off: macOS 14.2+ only, and a small extra latency (one I/O buffer, a few ms).
- **Feedback protection:** Sound Equalizer excludes its own process from the tap, so it never re-captures its own output.
- **Why no Dolby presets?** Dolby Atmos/Audio processing is proprietary and licensed, so it cannot be shipped in an
  open-source app. *Spatial Sound* is an original, open alternative (mid/side widening that keeps centred voices intact).
- **Clipping:** with *Prevent clipping* on, the preamp is lowered by the largest boost; a hard clamp is the last safety net.
- **Volume keys** keep working: the tap captures audio before the device volume is applied.
- **Device changes** (headphones, AirPods, HDMI) and sample-rate changes rebuild the tap automatically.

## Troubleshooting

| Symptom | Fix |
|---|---|
| No sound when EQ is on | Permission was denied. Allow Sound Equalizer in *Privacy & Security › Screen & System Audio Recording*, then toggle the EQ off and on. |
| EQ has no effect | Same as above; also check the app was launched from `Sound Equalizer.app`, not the raw binary. |
| Sound stuck muted after a crash | Quit Sound Equalizer; macOS removes the private tap with the process. As a last resort: `sudo killall coreaudiod`. |

## License

Apache License 2.0 — see [LICENSE](LICENSE).

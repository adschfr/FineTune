<p align="center">
  <img src="assets/icon.png" width="128" height="128" alt="FineTune Neo app icon">
</p>

<h1 align="center">FineTune Neo</h1>

<p align="center">
  A volume slider for every app, right in your Mac's menu bar.<br>
  Built on <a href="https://github.com/ronitsingh10/FineTune">FineTune</a> by Ronit Singh.
</p>

<p align="center">
  <a href="https://github.com/adschfr/FineTune-Neo/releases/latest/download/FineTune-Neo.dmg"><img src="assets/download-badge.svg" alt="Download for macOS" height="48"/></a>
</p>

<p align="center">
  <a href="https://github.com/adschfr/FineTune-Neo/releases/latest"><img src="https://img.shields.io/github/v/release/adschfr/FineTune-Neo?style=for-the-badge&labelColor=1c1c1e&color=0A84FF&logo=github&logoColor=white" alt="Latest Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPLv3-3a3a3c?style=for-the-badge&labelColor=1c1c1e" alt="License: GPL v3"></a>
  <a href="https://ko-fi.com/adschfr"><img src="https://img.shields.io/badge/Tip_on_Ko--fi-FF5E5B?style=for-the-badge&labelColor=1c1c1e&logo=ko-fi&logoColor=white" alt="Tip on Ko-fi"></a>
  <a href="https://www.apple.com/macos/"><img src="https://img.shields.io/badge/macOS-15.4%2B-3a3a3c?style=for-the-badge&labelColor=1c1c1e&logo=apple&logoColor=white" alt="macOS 15.4+"></a>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="assets/screenshot-main.png" alt="The FineTune pop-up with a volume slider for each output and each app, and a picker that sends one app to several outputs" width="700">
</p>

FineTune Neo sits in your menu bar and gives every app its own volume. Turn the call up and the music down, send one app to your headphones and another to the speakers, and shape the sound with an EQ. It's free and open source.

Neo started as a fork of [FineTune](https://github.com/ronitsingh10/FineTune) by Ronit Singh, and I'm grateful for his work. I began changing it because of my TV. It has no volume control of its own, so FineTune is the only thing between me and full volume, and every so often a video started at exactly that. Fixing it led to the next thing, and the one after that. Neo is where all of it ended up.

> FineTune Neo was called FineTune Fork until 2026.11.1. Same app, clearer name.

## What it does

- **A volume for every app.** Each app gets a slider and a mute button, and the quiet ones a boost of up to 4x.
- **Sound where you want it.** Send an app to one output or to several at once, or let it follow the system.
- **An EQ per app.** Ten bands with presets, plus AutoEQ correction profiles for thousands of headphones.
- **Volume for outputs that have none.** A TV or monitor over HDMI gets a real volume, and the volume keys work on it.
- **Devices come and go.** You decide which output wins when several are connected. Apps return to a device when it's back, with their volume, routing and EQ.
- **Shortcuts for the things you do all day.** App volume, mute, the pop-up, and a switcher for outputs that works like ⌘Tab.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/switcher-dark.png">
    <img src="assets/switcher-light.png" alt="The output switcher with three outputs and three microphones" width="384">
  </picture>
</p>

<details>
<summary><strong>The full feature list</strong></summary>
<br>

**Volume Control**

- **Per-app volume.** Individual sliders and mute for each application
- **Per-app volume boost.** 2x / 3x / 4x gain presets
- **Pinned apps.** Keep apps visible in the menu bar even when they're not playing, so you can configure volume, EQ, and routing in advance
- **Ignore apps.** Completely disengage FineTune from specific apps. Tears down the audio tap so the app returns to normal macOS audio
- **Scroll-wheel volume.** Hover any slider in the popup, the HUD, or the EQ panel and scroll to adjust.

**Keyboard**

- **Global volume hotkeys.** Bind your own keys to **App Volume Up**, **App Volume Down**, and **App Mute** from Settings → Shortcuts. The "app" is whichever is currently making sound, so volume-down while a YouTube tab plays behind a foreground Terminal turns down YouTube, not the terminal. If nothing is audible, the hotkey falls through to the frontmost app.
- **Toggle the popup from anywhere.** Bind a hotkey to **Toggle FineTune Popup** and the menu bar opens or closes on demand, including from full-screen apps.
- **Configurable step size.** Pick **Coarse / Normal / Fine / Extra-Fine** under Settings → Shortcuts → Volume Step. The same setting governs the F10–F12 media keys, the global hotkeys, and the popup's arrow-key navigation.
- **Hold to ramp, auto-unmute on volume-up.** Holding App Volume Up or Down emits repeats the way macOS does for arrow keys. Volume-up while muted unmutes and sets the new level in one keystroke.
- **Drive the popup with the keyboard.** Once the popup is open, **↑ / ↓** move between rows, **← / →** adjusts the focused row's volume (Shift = 2× step), **M** toggles mute, **Return / Space** activates, **Tab** switches between Output and Input device tabs, **Esc** closes. The focused row autoscrolls to center as you arrow through.

**Audio Routing**

- **Multi-device output.** Route audio to multiple devices simultaneously
- **Audio routing.** Send apps to different outputs or follow system default
- **Device priority.** Choose which device FineTune switches to when a new device connects, with automatic fallback on disconnect
- **Auto-restore.** When a device reconnects, apps automatically return to it with their volume, routing, and EQ intact

**EQ & Correction**

- **10-band EQ.** 20 presets across 5 categories
- **User EQ presets.** Save, rename, and manage custom EQ configurations per app
- **AutoEQ headphone correction.** Search thousands of headphone profiles or import your own ParametricEQ.txt files for per-device frequency response correction
- **Loudness compensation.** Automatic bass and treble correction at low volumes using ISO 226:2023 equal-loudness contours, with real-time level management to keep perceived loudness consistent

**Devices & System**

- **Input device control.** Monitor and adjust microphone levels
- **Alert volume.** Control macOS notification and alert volume from settings
- **Smart volume backend.** FineTune auto-picks hardware, DDC, or software volume per device. If the hardware slider on a USB DAC or HDMI output doesn't actually control level, force software volume from the device inspector and FineTune remembers the choice for that device
- **Device inspector.** Tap the info button on any device row for sample rate (with picker), transport, UID copy, hog-mode banner, and the software-volume override
- **Hide devices.** Eye toggle in edit mode hides output and input devices you don't want in the list, mirroring the app-hide flow
- **Bluetooth device management.** Connect paired devices directly from the menu bar
- **Monitor speaker control.** Adjust volume on external displays via DDC
- **Media keys and volume HUD.** Opt in F10 through F12 control for the default output device, with an optional Tahoe or Classic onscreen HUD. Turn the HUD off when another app already displays volume changes. The write goes through FineTune's volume pipeline, so keys keep working on USB interfaces and HDMI outputs where macOS's own keys are greyed out because the hardware slider is broken.
- **Menu bar icon.** Pick a style in Settings. The **Speaker** style shows the real level, for the output, the microphone or both, and switches to a slashed speaker when muted. All styles briefly show the new output's symbol when the device changes.
- **Menu bar app.** Lightweight, always accessible
- **URL schemes.** Automate volume, mute, device routing, and more from scripts

**Appearance**

- **Light or Dark theme.** Settings → General → Theme matches macOS or locks FineTune to Light or Dark. The menu bar popup, every popover, and the volume HUD switch immediately.
- **Popup density.** Settings → General → Popup Size picks **Compact / Comfortable / Spacious** with a live tile preview. Compact fits more apps on small screens, Spacious gives bigger hit areas for trackpads.

</details>

## What Neo does differently

Neo is based on FineTune 1.9.0 and keeps all of its features. Most of what's different is underneath, in the places where sound used to slip through or get stuck:

- **No full-volume blast when playback starts.** Audio that starts before FineTune processes it is held back instead of playing unprocessed.
- **Your Mac can sleep while nothing plays.** Silent apps keep their tap, but it stops running after 10 seconds and starts again within milliseconds when the app plays.
- **Short output dropouts are handled.** A TV that drops off HDMI for a moment no longer leaves apps or system sounds on the MacBook speakers.
- **A switched-off screen gives up the sound.** A TV or monitor that is disabled in macOS while its cable stays plugged in counts as disconnected, so apps move to your next output and return when the screen is back.
- **A dead output doesn't take your sound down with it.** If a TV accepts sound and plays none of it, Neo moves on to the next output and comes back once it works again.
- **New helper processes are covered.** A new browser tab or a sound played from Terminal joins the app's existing tap.
- **Safer on outputs without their own volume.** No full volume after a display powers back on, and calls stay under your volume there too.
- **Over 20 open pull requests from the original are merged**, among them AirPlay selection, Bluetooth fixes, output format changes and the HUD over full-screen apps.
- **Tests for the audio lifecycle.** They run without touching your settings, permissions or the installed app.

The full list with issue numbers is in [FORK.md](FORK.md), the changes per release in [CHANGELOG.md](CHANGELOG.md).

## Install

1. Download [FineTune-Neo.dmg](https://github.com/adschfr/FineTune-Neo/releases/latest/download/FineTune-Neo.dmg), open it and drag **FineTune Neo** to Applications.
2. The app is not notarized by Apple, so macOS blocks the first launch. Open it once and click **Done**. Then open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. In Terminal, this does the same: `xattr -dr com.apple.quarantine "/Applications/FineTune Neo.app"`
3. Grant **Screen & System Audio Recording** when asked. You do this once, updates keep the permission.
4. Click the FineTune icon in your menu bar. Apps playing audio appear automatically.

Good to know:

- Neo installs next to the original FineTune and keeps its own settings. Don't run the two at the same time, though: both would process the same apps.
- Neo updates itself if you let it. It asks on the second launch whether to check for new versions, and **Settings → Updates** has the switch and a **Check Now** button.
- The Homebrew cask `finetune` installs the original, not Neo.

### Coming from FineTune Fork

Install Neo and open it. It takes over your settings, asks to quit FineTune Fork if it's still open, and offers to move it to the Trash.

To macOS, Neo is a new app. So it asks for the audio permission once more, and for Accessibility if you use the media keys. **Launch at Login** needs to be switched on again too.

### Build from source

```bash
git clone https://github.com/adschfr/FineTune-Neo.git
cd FineTune-Neo
./scripts/install-neo.sh
```

This needs Xcode. It builds a Release, installs it as `/Applications/FineTune Neo.app` and launches it. [FORK.md](FORK.md) explains signing and the test script.

> **Tip:** Want FineTune to switch to a specific device whenever you connect it? Open edit mode (pencil icon) and drag it above the built-in speakers. You do this once, and the order is kept.

## Documentation

- **[AutoEQ & Headphone Correction](guide/autoeq.md)**: Apply frequency correction from the [AutoEQ](https://github.com/jaakkopasanen/AutoEq) project, import [EqualizerAPO](https://sourceforge.net/projects/equalizerapo/) profiles, or browse [autoeq.app](https://www.autoeq.app/)
- **[URL Schemes](guide/url-schemes.md)**: Automate FineTune from Terminal, [Shortcuts](https://support.apple.com/guide/shortcuts-mac), [Raycast](https://raycast.com), or scripts
- **[Troubleshooting](guide/troubleshooting.md)**: Permission issues, missing apps, audio problems

## Known issues

- **Screen recordings with system audio contain the sound twice**, which makes it sound tinny or hollow. Recorders capture each app's audio before FineTune mutes it at the output, plus FineTune's processed copy. While recording, quit FineTune Neo or ignore the app you record (edit mode, eye icon). On a TV or monitor without its own volume control, an ignored app plays at full volume. Details in [CHANGELOG.md](CHANGELOG.md).
- **AirPods can take the sound back.** With AirPods in your ears, macOS sometimes moves the sound back to them right after you pick another output in FineTune, or when playback starts again after a pause. That's the system's automatic switching, which doesn't count a choice made in FineTune as yours. I'm looking into it.

## What's next

- **Keeping up with macOS.** Neo is developed and tested on macOS 27.2.
- **Ideas:** mute FineTune's outputs while you dictate, for example with MacWhisper.

## Contributing

- **Report a bug:** [open an issue](https://github.com/adschfr/FineTune-Neo/issues). For audio problems, include your macOS version, the output device (for example "TV over HDMI") and which apps were playing.
- **Contribute code:** see [CONTRIBUTING.md](CONTRIBUTING.md).

## Requirements

- macOS 15.4 (Sequoia) or later, Apple silicon or Intel
- Screen & System Audio Recording permission (asked on first launch)

## Support

FineTune was created by [Ronit Singh](https://github.com/ronitsingh10/FineTune). Neo builds on his work and is maintained by [adschfr](https://github.com/adschfr). It stays free and open source. If Neo made your day a little easier, you can support its maintenance on Ko-fi. Not expected, but appreciated.

[![Support on Ko-fi](https://img.shields.io/badge/Support_on_Ko--fi-FF5E5B?style=for-the-badge&logo=ko-fi&logoColor=white)](https://ko-fi.com/adschfr)

## License

[GPL v3](LICENSE). FineTune © 2026 Ronit Singh. Changes in FineTune Neo © 2026 adschfr.

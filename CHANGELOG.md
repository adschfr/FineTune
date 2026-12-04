# Changelog

FineTune Neo versions follow YEAR.MONTH.N: the year and month of the release, then a running number within that month starting at 0. The current version is in [VERSION](VERSION). Until 2026.11.1 the app was called FineTune Fork. Its first release was 1.9.0-fork.1, based on FineTune 1.9.0 by Ronit Singh.

## 2026.12.1 (2026-12-04)

### Fixed

- **Paused apps staying silent.** When an output changed its audio format while an app was paused, that app stayed silent after you pressed play, and its level meter stayed empty. Restarting FineTune brought the sound back. Bluetooth headphones can change their format when an app starts or stops recording through their microphone, for example for dictation. This came in with 2026.12.0. If an app still goes silent like this, please [open an issue](https://github.com/adschfr/FineTune-Neo/issues).
- **Scrolling over the icon on a display connected later.** With **Scroll to Change Volume** on, the icon in the menu bar of a display that was connected while FineTune ran did not react to scrolling. FineTune now finds it within a couple of seconds.
- Building from source failed on a fresh clone.

## 2026.12.0 (2026-12-03)

This release has fixes, a few additions and a new name for the app.

### FineTune Fork is now FineTune Neo

The app is the same. It has a new name and its own icon, so it is easier to tell apart from the original. When you update:

- **Your settings come along.** Neo copies them on its first launch. From then on it keeps them in a folder of its own, apart from the original FineTune.
- **macOS takes Neo for a new app.** It asks for the audio permission once more, and for Accessibility if you use the media keys. **Launch at Login** needs to be switched on again too. That should be the last time. Neo now has a fixed signature, so updates keep your permissions. If macOS asks again after an update, please tell me.
- **The old app can be removed.** Neo asks to quit FineTune Fork if it's still open and offers to move it to the Trash.

### Fixed

These are the cases I ran into myself or was told about. I looked into each of them and changed what caused it. If one still shows up on your Mac, or something else does, please [open an issue](https://github.com/adschfr/FineTune-Neo/issues). I'm glad to hear about it.

- **A loud burst when sound moved to a TV.** If your TV or monitor has no volume control of its own, FineTune is the only volume control. When sound moved there while it was playing, it could play at full level for a moment. Every app is now muted on all outputs first and starts on the new one at that output's volume.
- **Silence when a TV accepted sound but played none.** This can happen over HDMI. FineTune used to keep trying for hours: every app stayed silent, and anything that made a sound hung for ten seconds. It now checks the output itself, moves on to the next one in your priority list after about half a minute, and tells you so in the output list. It comes back on its own once the output works again.
  <br><picture><source media="(prefers-color-scheme: dark)" srcset="assets/stalled-notice-dark.png"><img src="assets/stalled-notice-light.png" alt="The note in the output list: Living Room TV Is Not Playing Sound" width="352"></picture>
- **The pop-up opening in the wrong place after launch.** On some setups, mostly with several or very wide displays, the pop-up could open at the bottom left of the screen or out of sight after FineTune started. The piece of code behind the pop-up asked where the icon was before macOS had decided. That code came from a project that is no longer maintained, so it now lives in FineTune itself, with this fixed at the source. I can't reproduce the bug on my own desk, so if you were affected, I'd like to hear whether it's gone.
- **Calls at full level on a TV.** FineTune leaves call apps alone during a call so that echo cancelling keeps working. With a TV or monitor that has no volume of its own, that could let a Teams call play at full level and ignore the volume keys, depending on which speaker Teams had picked. While such an output is connected, calls now go through FineTune like everything else.
- **The volume keys ask for their permission.** They need Accessibility to work, and until now FineTune only said so in a corner of the settings. On a new install the keys just did nothing. Now macOS asks once at launch.
- **Shortcut fields that took no keys.** On macOS 26 and later the shortcut fields under Settings → Shortcuts often looked selected but took no keys, and all you got was the system beep. The library behind them had fallen behind the system. It's up to date now.
- **AirPods switching back from an iPhone to the Mac.** When AirPods switched to an iPhone, the Mac took them back, because FineTune kept using them for a moment. That part is fixed. Picking another output on the Mac while the AirPods are in your ears is partly fixed: FineTune should no longer cause the switch back, but macOS still can. Thanks to [oenderg](https://github.com/oenderg), who tracked this down in [#1](https://github.com/adschfr/FineTune-Neo/pull/1).

### Added

- **Updates from inside the app.** Neo can now look for new versions and install them. It asks once whether it should check on its own, and you'll find the switch and a **Check Now** button under Settings → Updates.
- **A switcher for outputs.** Give **Switch Audio Device** a shortcut under Settings → Shortcuts and a small switcher opens right at your pointer, wherever that is on screen. It works like ⌘Tab: hold the modifier keys, press the key again to move on, let go to switch. One quick press takes you back to the output you used before. Arrow down gets you to the microphones, and the pointer works too. The options are at the top of the Shortcuts tab: open it at the pointer or in the middle of the screen, with or without microphones, and untick the devices you never switch to.
  <br><picture><source media="(prefers-color-scheme: dark)" srcset="assets/switcher-dark.png"><img src="assets/switcher-light.png" alt="The output switcher with three outputs and three microphones" width="384"></picture>
- **A shortcut for the settings.** **Open FineTune Settings** under Settings → Shortcuts opens the settings window from anywhere.
- **A warning when two shortcuts collide.** If you record a shortcut another FineTune action already has, FineTune tells you which one instead of letting both fire. It can't see the shortcuts of other apps.
- **The speaker icon follows the volume.** With the icon style **Speaker**, the waves fill smoothly with the volume instead of jumping between four pictures. It can show the microphone too, or both, under Settings → General → **Level Shown**.
  <br><picture><source media="(prefers-color-scheme: dark)" srcset="assets/menubar-levels-dark.png"><img src="assets/menubar-levels-light.png" alt="The speaker icon in the menu bar at several volume levels, muted, and next to the microphone" width="496"></picture>
- **Scroll over the menu bar icon to change the volume.** It's off by default. The switch is under Settings → General → **Scroll to Change Volume**. Only a scroll that starts on the icon counts, so a page scroll that drifts up there doesn't change the volume. The volume rises no faster than with the volume key held. Two switches below it turn that limit off or reverse the direction. Idea from [ronitsingh10/FineTune#492](https://github.com/ronitsingh10/FineTune/issues/492).

### Changed

- **The pop-up uses glass.** On macOS 26 and later the pop-up uses the same glass as the system's menus and panels, so what's behind it shows through in colour instead of grey. On earlier versions it looks as before.
- **The menu bar icon may move once.** FineTune's icon now has a name of its own, so macOS and tools like Hidden Bar can keep track of it. On macOS 26 and later the system takes it for a new icon the first time and puts it at the left end of your icons. Hold ⌘ and drag it back to where you want it. It stays there from then on.
- **Switching outputs is quicker.** Apps that aren't playing anything now move at once, without a crossfade. Leaving AirPods, the sound now cuts over instead of crossfading, because the crossfade made them switch back.

## 2026.11.1 (2026-11-11)

### Added

- **A TV or monitor whose screen is switched off no longer keeps the sound.** When a display is disabled in macOS while its cable stays plugged in, macOS still offers it as an audio output and keeps it as the default. FineTune now treats that output as disconnected after 3 seconds: apps move to the next device in your priority list, and they move back when the screen returns. Nothing is hidden while the screens sleep. Turn it off under Settings → Audio → **Disconnect Outputs of Switched-Off Displays** if you use a display for sound only. A display that is merely set to another input is still seen as on.

### Fixed

- **Paired Bluetooth headphones stay in the list after a restart.** macOS can forget what a disconnected device offers until it has connected once, and FineTune then left it out of **Paired**. FineTune now reads the device class that is stored with the pairing. Bluetooth speakers get a speaker icon instead of headphones.
- The notes under **Headphones as output only** in Settings → Audio are laid out like the rest of the row, and the status line only shows while the option is on.

### Changed

- The unfinished catch-all tap was removed from the code and parked on a branch. It was never active in a release. [FORK.md](FORK.md#parked-catch-all-tap) says what it was for and why it is paused.

## 2026.11.0 (2026-11-08)

### Fixed

- **Sound starts at once when an app plays again.** After 10 seconds of silence FineTune pauses an app's tap and wakes it when the app plays again. On macOS 27.2 the signal FineTune waited for never arrives for an app that is already running, such as Firefox, so sound started up to 10 seconds late, or only after a volume key press. FineTune now also listens to a signal that arrives within milliseconds.
- **A short output dropout no longer leaves apps on the wrong device.** When a TV or monitor drops off HDMI for a moment, FineTune moves the apps to the fallback output and back. If the display came back while apps were still being moved, some stayed on the fallback, for example the MacBook speakers, while FineTune showed the display as the output. Moves now run one after another and always go to the latest target.
- **System sounds keep following the default output across a dropout.** FineTune took macOS moving system sounds during a dropout for a user choice and turned "follow default" off for good, so alerts stayed on the MacBook speakers. If this happened to you, pick **System Audio** (follows the macOS default) for **System Sounds** in Settings → Audio once.
- Tap and device events are kept in the system log, so a reported problem can be traced afterwards.

### Changed

- Version numbers follow YEAR.MONTH.N.

### Known issues

- **Sound on Bluetooth headphones sometimes starts only after a volume key press.** Seen once after AirPods reconnected; the cause is not found yet. If it happens to you, note the time and [open an issue](https://github.com/adschfr/FineTune-Neo/issues). FineTune now keeps the events needed to trace it.
- **Screen recordings with system audio contain the sound twice**, which makes it sound tinny or hollow. Recorders such as CleanShot X or OBS capture each app's audio before FineTune mutes it at the output, and they also capture FineTune's processed copy, which arrives about 26 ms later. macOS gives an app no way to hide its audio from recorders. While recording, quit FineTune Fork, or ignore the app you record (edit mode, eye icon). On an output without its own volume control, such as a TV over HDMI, an ignored app plays at full volume. Reported upstream as [ronitsingh10/FineTune#118](https://github.com/ronitsingh10/FineTune/issues/118) and [ronitsingh10/FineTune#292](https://github.com/ronitsingh10/FineTune/issues/292).

## 1.9.0-fork.1 (2026-10-29)

First release of the fork, based on FineTune 1.9.0.

- No full-volume blast when playback starts: audio that starts before FineTune processes it is held back instead of playing unprocessed.
- The Mac can sleep while nothing plays: silent apps keep their tap, but it stops running after 10 seconds.
- New helper processes, such as a new browser tab, join the app's existing tap.
- Safer on outputs without their own volume control: no full volume after a display powers back on, and call passthrough stays off where an untapped call would play at full scale.
- Over 20 upstream pull requests merged, among them AirPlay selection, Bluetooth fixes, output format changes and the HUD over full-screen apps.

The full list with issue numbers is in [FORK.md](FORK.md).

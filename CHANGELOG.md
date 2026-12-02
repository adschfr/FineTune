# Changelog

FineTune Fork versions follow YEAR.MONTH.N: the year and month of the release, then a running number within that month starting at 0. The current version is in [VERSION](VERSION). The first fork release was 1.9.0-fork.1, based on FineTune 1.9.0 by Ronit Singh.

## 2026.12.0 (unreleased)

### Fixed

- **No loud burst when sound moves to a TV or monitor while it plays.** On an output without its own volume control FineTune is the only volume. When the output changed during playback, for example from the MacBook speakers or AirPods to a TV, the sound could hit the TV at full level for a fraction of a second. Two things caused it: the app reached the new output before FineTune's tap did and played there unmuted (measured: 0.3 s), and the new tap started with the volume of the old output. FineTune now mutes each app on all outputs at once, starts on the new output with that output's volume, and moves the app that is playing first. Apps that follow the default output are captured in stereo while such an output is connected or known.
- **An output that accepts sound but plays none no longer silences the Mac.** Seen with a TV over HDMI: macOS reported the output as started, but no sound ever reached it. FineTune kept rebuilding its taps on that output every 25 seconds, the apps stayed silent, and everything that started a sound hung for 10 seconds. FineTune now checks the output itself when an app gets no sound through. If the output does not respond, FineTune treats it as disconnected, moves to the next output in your priority list and says so in the output list. It checks the output every 30 seconds and returns when it works again.
- **AirPods that switch to an iPhone are no longer pulled back to the Mac.** When AirPods moved to another device, FineTune moved its paused apps to the next output, and for that it briefly restarted their sound stream on the AirPods. macOS took this as the Mac using the AirPods and moved them back. Paused apps now change outputs without a sound stream on the old or the new output, and an app that has just stopped playing is treated as paused. Choosing another output while sound plays through AirPods no longer springs back to the AirPods either: FineTune used to blend the sound over, the AirPods kept playing for a moment, and macOS took that as a reason to make them the output again. The sound now stops on the AirPods at once and starts on the new output. Found and traced by [oenderg](https://github.com/oenderg) in [#1](https://github.com/adschfr/FineTune/pull/1).

### Added

- **The speaker icon in the menu bar shows the level without steps, and can show the microphone.** With the icon style **Speaker**, the waves fill gradually with the volume instead of jumping between four pictures. Under Settings → General → **Level Shown** you choose the output volume, the microphone level, or both side by side. It uses the system symbols, so it matches the other icons in the menu bar. In this style the volume keys no longer flash the device icon, because the icon shows the level itself.
- **Scroll over the menu bar icon to change the volume.** It changes the current output without opening FineTune, with the same steps as the volume keys on a mouse wheel and smoothly on a trackpad. It is off until you turn it on under Settings → General → **Scroll to Change Volume**. Two things keep it from surprising you: the scroll has to start on the icon, so a page scroll that drifts up to the menu bar changes nothing, and the volume rises no faster than with the volume keys held down, however hard you swipe. Lowering is not limited. With the option on, two more appear below it: **Limit How Fast Volume Rises** turns that limit off, and **Reverse Scroll Direction** makes scrolling down the louder direction. Suggested in [ronitsingh10/FineTune#492](https://github.com/ronitsingh10/FineTune/issues/492).
- `scripts/save-audio-logs.sh` saves the recent log entries of FineTune, coreaudiod and Bluetooth audio to `~/Library/Logs/FineTune Fork/`. Run it right after a dropout, so the cause can still be traced when macOS has dropped the entries.

### Changed

- **Switching outputs is quicker when apps are silent.** FineTune blends an app from the old output to the new one. For an app that has been silent for a while there is nothing to blend, and FineTune used to wait for the blend until a timeout (0.2 s per app, 0.75 s on Bluetooth). Silent apps now move at once, and apps that are playing are blended as before.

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

- **Sound on Bluetooth headphones sometimes starts only after a volume key press.** Seen once after AirPods reconnected; the cause is not found yet. If it happens to you, note the time and [open an issue](https://github.com/adschfr/FineTune/issues). FineTune now keeps the events needed to trace it.
- **Screen recordings with system audio contain the sound twice**, which makes it sound tinny or hollow. Recorders such as CleanShot X or OBS capture each app's audio before FineTune mutes it at the output, and they also capture FineTune's processed copy, which arrives about 26 ms later. macOS gives an app no way to hide its audio from recorders. While recording, quit FineTune Fork, or ignore the app you record (edit mode, eye icon). On an output without its own volume control, such as a TV over HDMI, an ignored app plays at full volume. Reported upstream as [ronitsingh10/FineTune#118](https://github.com/ronitsingh10/FineTune/issues/118) and [ronitsingh10/FineTune#292](https://github.com/ronitsingh10/FineTune/issues/292).

## 1.9.0-fork.1 (2026-10-29)

First release of the fork, based on FineTune 1.9.0.

- No full-volume blast when playback starts: audio that starts before FineTune processes it is held back instead of playing unprocessed.
- The Mac can sleep while nothing plays: silent apps keep their tap, but it stops running after 10 seconds.
- New helper processes, such as a new browser tab, join the app's existing tap.
- Safer on outputs without their own volume control: no full volume after a display powers back on, and call passthrough stays off where an untapped call would play at full scale.
- Over 20 upstream pull requests merged, among them AirPlay selection, Bluetooth fixes, output format changes and the HUD over full-screen apps.

The full list with issue numbers is in [FORK.md](FORK.md).

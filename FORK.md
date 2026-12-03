# FineTune Neo: technical notes

FineTune Neo is a maintained fork of [ronitsingh10/FineTune](https://github.com/ronitsingh10/FineTune) based on v1.9.0,
maintained by [adschfr](https://github.com/adschfr) since 2026-10-21. Until 2026.11.1 it was called FineTune Fork.

It installs as **FineTune Neo** (`com.adschfr.FineTuneNeo`) next to upstream FineTune and keeps its files in
`~/Library/Application Support/FineTune Neo`. Run only one of the two at a time, because both would tap the same apps.

On its first launch FineTune Neo copies what FineTune Fork left behind: the settings folder
`~/Library/Application Support/FineTune`, which the fork shared with upstream, and the values stored under
`com.adschfr.FineTuneFork`, such as shortcuts. Nothing is moved or deleted. A FineTune Fork that is still open
is asked to quit, and an installed copy can be moved to the Trash from the same dialog.

## Build and install

```bash
./scripts/install-neo.sh
```

Builds a Release, installs it to `/Applications/FineTune Neo.app` and launches it. Requires Xcode.
Without a signing certificate in the keychain the app is signed ad hoc, and the audio capture
permission has to be granted again after every build. With an Apple Development certificate (a free
Personal Team in Xcode is enough) it is signed with that, so macOS keeps the permission across builds.
Hardened runtime stays off, so the embedded Sparkle framework loads.

## Releases and updates

```bash
./scripts/package-neo.sh
```

Builds a universal Release and writes `build/release/FineTune-Neo.dmg` and `build/release/appcast.xml`.
Both are attached to the GitHub release tagged `v<version>`. Installed copies read
`releases/latest/download/appcast.xml`, so a new version is offered as soon as the latest release
carries an appcast with a higher build number. A release without that file breaks the update check.

Releases are signed with a self-signed certificate named "FineTune Neo Release", not ad hoc. macOS ties
the permissions to the certificate instead of one build's hash, so they survive updates. The
certificate names nobody; a personal Apple Development certificate would publish its owner's name with
every download. The update itself is signed with Sparkle's EdDSA key, whose public half is in
`Info.plist`. Both private keys exist only on the maintainer's Mac, and `scripts/signing.sh` holds the
details. The app is not notarized, so macOS still asks to allow the first launch.

```bash
./scripts/test.sh
```

Runs the unit tests with their own DerivedData in `build/test`. Debug builds use the bundle ID
`com.adschfr.FineTuneNeo.dev`, and the test host starts a minimal app (`AppEntry.swift`) instead of
FineTune, so a test run does not create taps, request permissions or touch the installed fork.

```bash
./scripts/save-audio-logs.sh
```

Saves the log entries of the fork, coreaudiod and Bluetooth audio from the last 60 minutes to
`~/Library/Logs/FineTune Neo/`. Run it right after a dropout, because macOS keeps these entries for
about half a day. The files hold app and device names, so remove those before sharing one.

## Fixes in this fork

- **No full-volume blast when playback starts** (#170, #268, #273, #455). Taps use `CATapMuted`, so
  audio that starts before the IO proc runs is held back instead of playing unprocessed. Taps of silent
  apps are kept and their IO proc is stopped after 10 s, then restarted when the app plays again,
  instead of being rebuilt from scratch.
- **No full-scale burst when a playing app moves to a software-volume output.** Apps that follow the
  default used a tap bound to one device, which mutes the app on that device only; after a default
  change the app reached the new output ahead of its tap. While a software-volume output is connected
  or known, every app gets the process-wide tap. The destination's gain is handed to the tap before the
  switch, and a routing pass moves audible apps first.
- **Suspended taps change devices without running IO.** A device switch used to restart a suspended
  tap's IO proc on the device it was leaving. On AirPods that had just moved to another device, macOS
  took that as the Mac using them and moved them back. A suspended tap is now rebuilt on the new device
  and stays stopped, also for a tap-source refresh and a sample-rate change, and a tap whose app has
  already stopped playing is suspended before it follows the default. Problem and cause were found by
  oenderg in [adschfr/FineTune-Neo#1](https://github.com/adschfr/FineTune-Neo/pull/1). A tap that is
  running when the default leaves its Bluetooth output is stopped at once, moved stopped and restarted
  on the new output instead of crossfaded: IO that lingers on AirPods for the length of a fade makes
  Smart Routing take them back and reset the default (measured: 65 ms after the change). That part
  of the pull request was right; the fork stops every such tap before the first one moves.
- **An output that accepts IO and delivers none counts as disconnected.** Seen on an HDMI output
  after its display came up: every start succeeded, no cycle arrived, Core Audio gave up after 10 s
  with `'stop'`, and the health monitor rebuilt taps on it without end. Before rebuilding a tap that
  gets no callbacks, the engine now runs a few cycles of silence on the device itself
  (`OutputClockProbe`). A device that stays silent is taken out of the device list, so the
  disconnect path moves the default and all taps along the priority list. It is probed every 30 s
  and returns when it runs. Not done when another tap renders on that output or no other output
  exists.
- **The menu bar pop-up code is part of the tree.** FluidMenuBarExtra, the package behind the pop-up,
  is no longer maintained (original archived, the variant in use unchanged since 2023). Its sources
  are now in `FineTune/Vendor/FluidMenuBarExtra` (MIT, license and notes there). The placement is
  plain geometry with tests, and a status item frame that has not settled after launch is no longer
  used as the anchor, which is what put the pop-up at the bottom left on some setups (#387).
- **Mac can sleep while nothing plays** (#465). Suspended taps do not hold the output device running.
- **New helper processes are covered** (#248, #373). When an app starts another audio process
  (a new browser tab, `afplay` in a terminal, Spotify video), the existing tap is updated in place.
- **Promoted tap no longer stays silent after a device switch** (#461).
- **Suspended taps resume within milliseconds.** On macOS 27.2 a running process posts no IsRunning
  change when it starts output, so the monitor also listens to its output-scope Devices list.
- **Short output dropouts no longer strand apps on the fallback.** Device-switch passes run one at a
  time and read the routing per tap when they reach it.
- **An output whose display is switched off counts as disconnected.** A display disabled in macOS keeps
  its audio device in Core Audio and stays the default output. FineTune matches the audio device to the
  online screens and falls back along the priority list until the screen returns. Fails open: unknown UID
  formats, screens never seen online, sleeping screens and short gaps change nothing.
- **Paired Bluetooth outputs stay listed when their cached service records are missing**, as after a
  restart. The Class of Device decides first, without a lookup; the records are only asked for a device
  whose class does not say audio output. The problem was found in the 2026-11-04 follow-up to #438.
- **System sounds keep following the default across a dropout.**
- **No full volume on a software-volume display after it powers back on** (#375).
- **Other macOS users keep their sound** while FineTune runs in one session (#418).
- **System Settings panes are not listed as apps** (#427).
- Call passthrough (#413) is not applied while an output without hardware volume is connected. An
  untapped app plays to the system default or to the device picked in its own speaker menu, not to
  where FineTune would route it, so the routing says nothing about where a call ends up. Before, a
  call could play on such an output at full scale.

## Parked: catch-all tap

FineTune taps each app on its own. Sound from anything without a tap (the first moment of a new app,
ignored apps, a tap that failed) reaches an output without a volume control at full level. The catch-all
was meant to close that gap with one extra tap per such output that holds back everything else.

It reached about 7,000 lines of app code plus tests and ran only in tests, never in a release.
Development was paused in November 2026: the remaining work was large, the benefit was limited to rare
moments, and a tap that holds back other apps' audio can itself cause silence or doubled sound when
something goes wrong. The code, its tests and the design notes are kept on the branch
[`park/catch-all`](https://github.com/adschfr/FineTune-Neo/tree/park/catch-all).

## Upstream pull requests merged

#409 prewarm/streaming detection, #339 AutoEQ for built-in audio, #344 DDC toggle, #347 and parts of
#412 HUD over fullscreen apps, #388 short sounds no longer faded, #406 and #445 HUD/URL/DDC fixes,
#407 percentage commit on click-away, #408 NaN safety net, #410 ISO 226 formula, #423 loudness
headroom, #478 AirPlay selection, #479 nested helper apps and one-channel audio, #446 dropdowns stay
on screen, #314 follow-default routing on reconnect, #413 call passthrough, #396 output format
changes, #383 option to hide the HUD, #438 paired Bluetooth outputs, #473 Bluetooth input guard,
and from #412 the menu bar panel position fix and auto-switch to newly connected outputs.

## Credits, license and support

FineTune was created by [Ronit Singh](https://github.com/ronitsingh10/FineTune) and is licensed under
the GNU General Public License v3 ([LICENSE](LICENSE)). This fork modifies it: changes by adschfr since
2026-10-21, each one dated in the git history. The fork is released under the same license, and the
original copyright notices stay in place.

If the fork helps you, you can support its maintenance on [Ko-fi](https://ko-fi.com/adschfr). To support
the original app, see [ronitsingh10/FineTune](https://github.com/ronitsingh10/FineTune).

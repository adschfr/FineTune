# FluidMenuBarExtra, kept in this tree

The menu bar pop-up of FineTune is built on FluidMenuBarExtra by Lukas Romsicki, in the
variant by Wade Tregaskis (version 1.5.1). Both are under the MIT license, see
`LICENSE-FluidMenuBarExtra.txt` in this folder.

It used to be a Swift package dependency. The original repository was archived in
November 2025 and the variant has had no code change since 2023, so fixes for newer
versions of macOS were not going to arrive that way. The sources now live here and are
maintained with the app.

## What differs from 1.5.1

- **The pop-up is no longer anchored to a status item frame that has not settled.** Right
  after launch AppKit reports the item's window as empty or parked below the bottom-left
  corner of the main screen. The pop-up then opened at the bottom left or off screen on
  some setups, mostly with several or very wide displays
  (ronitsingh10/FineTune#387, wadetregaskis/FluidMenuBarExtra#3). `PanelPlacement` decides
  whether a frame can be used, and until it can the placement is tried again every 50 ms.
- **The placement is plain geometry** in `PanelPlacement.swift`, with unit tests in
  `FineTuneTests/PanelPlacementTests.swift`.
- **Empty or non-finite content sizes are ignored**, and several size updates in one turn
  of the run loop resize the window once.
- **The status item has a name of its own** (`StatusItemAutosave`), so the system and menu
  bar managers can keep track of it. On macOS 26 and later the item counts as new once.
- **On macOS 26 and later the window background is glass** (`NSGlassEffectView`), as in the
  last commit of the original project; before that it stays the popover material.
  `defaults write <bundle id> FineTunePopupGlass -bool NO` brings the material back at the
  next launch, for comparing the two.
- The code builds under Swift 6 with the app's settings and without warnings: the status
  item class is main-actor code, the event monitors hop to the main actor explicitly.

The idea of a pure placement policy with an anchor check comes from the fork by Adam Różyński
(rurza/fluid-menu-bar-extra, MIT), which is built differently and was not taken over as a whole.

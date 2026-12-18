# Velo

A high-performance, native macOS window manager built with Swift 6 and a lock-free event pipeline.

[![CI](https://github.com/rispika/Velo/actions/workflows/ci.yml/badge.svg)](https://github.com/rispika/Velo/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-black?logo=apple)](https://github.com/rispika/Velo)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift)](https://github.com/rispika/Velo)
[![License](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

English | [简体中文](README.zh-CN.md)

---

## Overview

Velo combines window tiling, TrackFlow gestures, Dock previews, Cmd-Tab Plus and Mission Control tools in **one native macOS process**. They share a window index, one event tap and an 8 MiB thumbnail cache. Accessibility requests run off the tap thread with a 150 ms messaging timeout.

The Release microbenchmark checks a **mean below 5 µs** across 100,000 events. It measures policy reads, routing and telemetry. Accessibility and rendering time are outside this measurement. Run `swift test -c release` to reproduce it. Mission Control checks fall from four per second to one every two seconds while idle and resume sooner on pointer movement.

## Features

### Meeting Safe Mode

Press **⌃⌥⇧P** or use the menu bar. Under **Snapping & Island**, add or remove private app bundle IDs and case-insensitive title keywords. Velo tries to stash matching visible windows, masks their titles and previews, and puts private apps last in Command-Tab Plus by default. Hold **Option** to peek. Turning the mode off restores windows stashed automatically.

Optional detection checks for a supported running meeting app and a busy default audio input every two seconds. Manual activation stays on until you turn it off. Detection can miss muted meetings or trigger during other recording. Check the desktop before sharing, especially for new, fullscreen, excluded or immovable windows. Velo cannot mask content inside another app or the visible edge strip.

With Edge Stash enabled, use the preview context menu or menu bar to stash a whole group. Use **⌃⌥⇧⌘←/→** to move it between displays, or the Quick Ring display sector (Shift for previous). Drag a Dock or Command-Tab window card to a side or corner to tile with adjacent windows, or to the center to maximize.

The presentation menu centers a 16:9 window in screen points and scales it down to fit. Trusted links support `velo://safe/on`, `velo://safe/off`, `velo://safe/toggle`, `velo://present/1080p`, `velo://present/720p`, `velo://present/900p`.

### Window Snapping & Layouts

- **54 tiling layouts** — halves, thirds, fourths, sixths, eighths, and a 3×3 ninth grid, all resolved from a single shared seam-width model (`SnapLayout.swift`).
- **Drag-to-edge/corner snapping** with live overlay previews, plus **vacant-slot smart suggestions** that snap a dragged window into the nearest free tile.
- **Snap Island** — drag to the top center and release to maximize, or select one of 12 zones for halves, thirds, quarters or maximize. Corners always beat vacant-slot suggestions.
- **Aero Shake** — shake a window to hide other applications while keeping the shaken app's windows visible; shake again to restore them.
- **Undo & Restore** — per-window pre-snap frame history, a Hide-All stacking-order restore stack, and a 1-second Esc undo after maximize.
- **Subsequent execution** — pressing the same shortcut repeatedly cycles through related layouts (e.g. half → two-thirds → third).

### TrackFlow & Split Divider

- **TrackFlow** — directional trackpad gestures on a window titlebar switch tiled windows before you lift your fingers; a ~1.5 s dwell confirms a held selection, straight-down minimizes, and spreading toggles native full screen. Pinch to select Close, pinch further for Quit, then lift to confirm. Spread to step back. Enable the Option requirement to protect browser and editor tabs.
- **Split Divider** — a translucent handle appears on live tiled seams; dragging resizes all adjacent windows in 2-way and 4-way center-divider arrangements, and double-clicking swaps a pair. Restore returns each window to its pre-drag frame.

### Dock Enhancements

- **Dock Preview** — hover a Dock icon for glass window cards with live `ScreenCaptureKit` thumbnails, a per-card close button, click-to-focus, and scroll-to-minimize.
- **Dock Lock** — pins the Dock against drift on multi-display setups, gated by a prerequisite check (bottom Dock, auto-hide off, separate Spaces on).
- **Flick Dock** — Windows-taskbar-style click toggle: click a Dock app icon to show/activate it, click again to minimize its visible windows, and click once more to restore them.

### Command-Tab Plus & Mission Control Pro

- **Command-Tab Plus** — an MRU app switcher with per-app live window cards and thumbnails, driven entirely by tap-thread intents.
- **Mission Control Pro** — detects Mission Control / App Exposé scenes, adding a hover close button and quick keyboard-shortcut quit over the hovered window without leaving the scene.

### Native Preferences & Live Diagnostics

- Native SwiftUI settings window with eight sections: General, Layouts & Shortcuts, Snapping & Island, TrackFlow, Dock, Cmd-Tab & Mission Control, Excluded Apps, and Performance & Diagnostics.
- Custom global shortcut recorder with conflict detection, global or module-specific app exclusions (TrackFlow, Snapping, Cmd-Tab Plus and Dock), and one-click JSON configuration import/export.
- On-device diagnostics: tap-callback latency histogram, tap-disable counter, thumbnail cache hit/miss rates, and RSS memory sampling.

The Quick Snap menu and shortcut recorder include quarter columns, three-quarter spans, sixths, ninths, and 10-point move and resize actions. Smart Tiling can place a main window next to two stacked windows. New actions start unbound. Reopen Velo.app to reach settings after hiding its menu bar icon.

## Snap Groups, workspaces and the quick ring

- Tile adjacent windows with Velo. Click a grouped card in Dock Preview or confirm a window in Cmd-Tab Plus to restore and raise the group. Right-click the card to minimize, ungroup or recall the last divider positions after retiling the same windows. Moving a window away removes it from the group.
- Under **Snapping & Island → Workspaces**, attach one local snapshot per display setup and choose an island preset. Optionally list running apps to focus or hide by bundle ID. Switch via the menu bar, assign **Next workspace**, or run `open 'velo://workspace/Deep%20Work'`. Only open trusted links.
- Enter a Focus identifier such as `com.apple.focus.work` or its suffix `Work` to opt into local Focus polling every five seconds. This depends on the undocumented macOS Assertions.json format. Missing access or unknown data leaves manual switching available. A custom Focus identifier may differ from its display name.
- The quick ring is off by default. Choose a function key, hold over the target window, point and release. The center cancels. The upper corners maximize or move to the next display, and the lower corners select outer thirds. Use Fn if required by your keyboard.
- With Dock previews and Screen Recording enabled, fast approaches can warm one visible window in the existing 8 MiB cache. Diagnostics counts fresh predicted images used by Dock cards against completed speculative captures.

## Power features and automation

In **Snapping & Island**, enable drag anywhere (⌃⌥ to move, ⌃⌥⇧ to resize from the nearest corner), choose whether to include background windows, and select a standard, ultrawide or combined island. Assign shortcuts for 70/30, 30/70 and centered 25/50/25 tiling in **Layouts & Shortcuts**.

Save a named snapshot there in Snapping & Island or use the menu bar for a timestamped snapshot. Velo stores visible window titles and frames locally, outside exported preferences. Restore matches the connected display UUIDs, then window identity or app and title. Automatic restore uses the newest match 1.3 seconds after display changes or wake.

Enable Stash to use ⌃⌘⇧ plus ←, → or ↓ at an outer edge. Click the 24-point strip or press ⌃⌘⇧↑ to peek. Press again to tuck the last window when the stack is empty. Velo attempts recovery on quit, disabling Stash and screen changes. Apps can refuse Accessibility moves.

Cmd-Tab Plus can use ⌥Tab and a paged all-window list. Type letters to search, use Delete to edit, ←/→ to navigate and ↑/↓ to page. Hold Control in addition to the trigger for W (close), Q (quit) or H (hide). VM and remote desktop passthrough is enabled by default.

With Velo installed, use macOS open or the included script. Arguments are case-sensitive. The script dispatches asynchronously.

```sh
open -g 'velo://layout/left70'
open -g 'velo://tile/wide'
open -g 'velo://snapshot/save'
open -g 'velo://snapshot/restore'
open -g 'velo://stash/right'
Packaging/velo stash peek
Packaging/velo safe toggle
Packaging/velo present 1080p
Packaging/velo layout centerHalf
Packaging/velo tile right70
```

Layout IDs follow LayoutID in SnapLayout.swift. Tile presets include twoColumns, threeColumns, quadGrid, masterAndStack, wide, left70 and right70. Stash accepts left, right, bottom and peek. Only open trusted action links, since they can rearrange windows or save a local snapshot.

## Requirements

- macOS 14.0 (Sonoma) or later
- Xcode 16 or later (Swift 6 toolchain)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build & Installation

```sh
git clone https://github.com/rispika/Velo.git
cd Velo

swift test      # run hostless core tests without generating the app project
make generate   # generate .build/Velo.xcodeproj from project.yml
make test       # run VeloCoreTests (Release, hostless unit tests + micro-benchmark)
make build      # build Release Velo.app into .build/DerivedData
make install    # build Release and stage-install to /Applications/Velo.app (with rollback)
make clean      # remove .build/
```

To develop in Xcode directly, run `xcodegen generate && open Velo.xcodeproj` (the generated `.xcodeproj` is git-ignored; `project.yml` is the single source of truth).

## Packaging and releases

Run `Packaging/package.sh` on macOS. It builds and verifies both architectures, creates a DMG, and generates `SHA256SUMS`, a Homebrew Cask from `Packaging/velo.rb` and signing notes under `.build/release/<version>/`. The manual Release workflow uploads these artifacts for inspection. Pushing a `vX.Y.Z` tag also publishes them to GitHub Releases with that version.

| GitHub Actions secrets | Result |
|---|---|
| None | Ad-hoc signature. Gatekeeper may block this build. |
| `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD` | Developer ID Application certificate and private key in a password-protected PKCS#12 file, imported into a temporary keychain for signing. |
| Signing secrets plus `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_PASSWORD` | Submit the signed DMG for notarization using an app-specific password, then staple and validate the ticket. |

The release notes state the actual signing status. To distribute through a Homebrew tap, copy the generated `velo.rb` into the tap’s `Casks/` directory after publishing the matching DMG.

## Permissions & Privacy

| Permission | Why it's needed |
|---|---|
| **Accessibility** | Window movement and geometry queries, global shortcuts, and gesture/event routing. |
| **Screen Recording** *(optional)* | Live thumbnails for Dock Preview and Command-Tab Plus. If not granted, Velo falls back to standard app icons. |

Velo runs entirely on-device. It makes no network calls, collects no analytics, and transmits no data.

## Architecture & Project Structure

```
.
├── project.yml             # XcodeGen project specification (single source of truth)
├── Info.plist              # App bundle metadata & permissions descriptions
├── Makefile                # Generate, build, test, install, and clean workflows
├── Resources/
│   └── AppIcon.icns        # Native macOS application icon
├── Sources/
│   ├── VeloAtomics/        # C11 lock-free SPSC ring buffer & atomics (header-only)
│   ├── VeloCore/           # Pure Swift 6 core: geometry, layouts, reducers, planning
│   │   ├── Concurrency/    #   SPSCRing
│   │   ├── Config/         #   SettingsStore, Telemetry
│   │   ├── Events/         #   InputContracts (tap reducer)
│   │   ├── Geometry/       #   ScreenGeometry, SnapLayout
│   │   ├── Modules/        #   TrackFlowFSM, AeroShakeDetector, DockLockPolicy
│   │   └── Windowing/      #   TilingEngine, WindowHistory
│   └── VeloApp/            # AppKit application target (LSUIElement agent)
│       ├── Adapters/       #   EventHub, AXExecutor, ThumbnailCache, WindowIndex, ...
│       ├── App/            #   AppCoordinator, WindowEngine
│       ├── Modules/        #   Snapping, TrackFlow, Dock, CommandTab, MissionControl
│       ├── Overlay/        #   Overlay panels
│       └── UI/             #   Settings, MenuBar, Onboarding, ShortcutRecorder
└── Tests/
    └── VeloCoreTests/      # Hostless unit tests + hot-path micro-benchmarks
```

See [`ARCHITECTURE.md`](ARCHITECTURE.md) for the full technical architecture, concurrency model, and core contracts.

## Contributing & License

Contributions are welcome — please read [`CONTRIBUTING.md`](CONTRIBUTING.md) first. Security issues should be reported privately per [`SECURITY.md`](SECURITY.md). See [Versioning](VERSIONING.md) for release rules and checks. Release history lives in [`CHANGELOG.md`](CHANGELOG.md).

Velo is released under the [MIT License](LICENSE).

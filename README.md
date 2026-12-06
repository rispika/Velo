# Velo

A high-performance, native macOS window manager built with Swift 6 and a lock-free event pipeline.

[![CI](https://github.com/rispika/Velo/actions/workflows/ci.yml/badge.svg)](https://github.com/rispika/Velo/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-black?logo=apple)](https://github.com/rispika/Velo)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift)](https://github.com/rispika/Velo)
[![License](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

English | [简体中文](README.zh-CN.md)

---

## Overview

Velo is a native window manager for macOS that treats input latency and memory footprint as first-class engineering constraints. Window snapping, gestures, and switching features are driven by a dedicated `CGEventTap` running on its own `CFRunLoop`, which hands events to the main actor through a lock-free single-producer/single-consumer ring buffer implemented in C11 atomics (`VeloAtomics`). All geometry uses Quartz Global Coordinates end to end, Accessibility IPC is batched and executed off the tap thread with a 0.15 s messaging timeout and Chromium/Electron acceleration, and GPU window thumbnails are served from a budgeted 8 MiB `ScreenCaptureKit` cache. The result is a window manager that stays responsive under load and idles at effectively zero background cost.

## Features

### Window Snapping & Layouts

- **54 tiling layouts** — halves, thirds, fourths, sixths, eighths, and a 3×3 ninth grid, all resolved from a single shared seam-width model (`SnapLayout.swift`).
- **Drag-to-edge/corner snapping** with live overlay previews, plus **vacant-slot smart suggestions** that snap a dragged window into the nearest free tile.
- **Snap Island** — a sleek text-free icon capsule that appears when dragging to the top edge, offering three groups of miniature screen layouts (8 zones): left/right halves, four quarters, and top/bottom halves.
- **Aero Shake** — shake a window to hide other applications while keeping the shaken app's windows visible; shake again to restore them.
- **Undo & Restore** — per-window pre-snap frame history, a Hide-All stacking-order restore stack, and a 1-second Esc undo after maximize.
- **Subsequent execution** — pressing the same shortcut repeatedly cycles through related layouts (e.g. half → two-thirds → third).

### TrackFlow & Split Divider

- **TrackFlow** — directional trackpad gestures on a window titlebar switch tiled windows before you lift your fingers; a ~1.5 s dwell confirms a held selection, straight-down minimizes, spreading maximizes, and staged pinch closes then quits the app with spread-to-step-back safety.
- **Split Divider** — a translucent handle appears on live tiled seams; dragging resizes all adjacent windows in 2-way and 4-way center-divider arrangements, and double-clicking swaps a pair.

### Dock Enhancements

- **Dock Preview** — hover a Dock icon for glass window cards with live `ScreenCaptureKit` thumbnails, a per-card close button, click-to-focus, and scroll-to-minimize.
- **Dock Lock** — pins the Dock against drift on multi-display setups, gated by a prerequisite check (bottom Dock, auto-hide off, separate Spaces on).
- **Flick Dock** — Windows-taskbar-style click toggle: click a Dock app icon to show/activate it, click again to minimize its visible windows, and click once more to restore them.

### Command-Tab Plus & Mission Control Pro

- **Command-Tab Plus** — an MRU app switcher with per-app live window cards and thumbnails, driven entirely by tap-thread intents.
- **Mission Control Pro** — detects Mission Control / App Exposé scenes, adding a hover close button and quick keyboard-shortcut quit over the hovered window without leaving the scene.

### Native Preferences & Live Diagnostics

- Native SwiftUI settings window with eight sections: General, Layouts & Shortcuts, Snapping & Island, TrackFlow, Dock, Cmd-Tab & Mission Control, Excluded Apps, and Performance & Diagnostics.
- Custom global shortcut recorder with conflict detection, per-app exclusions, and one-click JSON configuration import/export.
- On-device diagnostics: tap-callback latency histogram, tap-disable counter, thumbnail cache hit/miss rates, and RSS memory sampling.

## Requirements

- macOS 14.0 (Sonoma) or later
- Xcode 16 or later (Swift 6 toolchain)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build & Installation

```sh
git clone https://github.com/rispika/Velo.git
cd Velo

make generate   # generate .build/Velo.xcodeproj from project.yml
make test       # run VeloCoreTests (Release, hostless unit tests + micro-benchmark)
make build      # build Release Velo.app into .build/DerivedData
make install    # build Release and stage-install to /Applications/Velo.app (with rollback)
make clean      # remove .build/
```

To develop in Xcode directly, run `xcodegen generate && open Velo.xcodeproj` (the generated `.xcodeproj` is git-ignored; `project.yml` is the single source of truth).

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

Contributions are welcome — please read [`CONTRIBUTING.md`](CONTRIBUTING.md) first. Security issues should be reported privately per [`SECURITY.md`](SECURITY.md). Release history lives in [`CHANGELOG.md`](CHANGELOG.md).

Velo is released under the [MIT License](LICENSE).

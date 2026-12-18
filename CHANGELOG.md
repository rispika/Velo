# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.4.0] - 2026-12-18

- Added directional window moves and focus across displays, whole-screen transfers, display swaps and bidirectional workspace cycling.
- Added a master switch, individual shortcut controls and optional cursor movement for display focus.
- Moved the default thirds shortcuts to Shift-Control-Option-1/2/3 to free the arrow keys for display moves. Existing custom bindings take priority.
- Excluded Meeting Safe Mode windows from display moves, swaps and focus selection.

## [1.3.0] - 2026-12-18

- Added Meeting Safe Mode, private window stashing and masked previews, optional meeting detection and presentation presets.
- Added group stash and display transfer, plus drag-to-snap from Dock and Command-Tab previews.
- Added safe and present URL routes and CLI commands.

## [1.2.4] - 2026-12-18

### Changed

- Cmd-Tab Plus centers a larger preview for a single window and scrolls long app lists. Search shows the match count and page range.

### Fixed

- Shortcut hints stay clear of the panel corners. Number keys match the current page and no longer cover previews.
- Untitled windows use app names when available. Hidden apps have an explicit indicator, and Settings explains the switcher toggle.

## [1.2.3] - 2026-12-14

### Fixed

- TrackFlow and Command-Tab ignore invalid process IDs and prefer live apps when macOS reports duplicate IDs.
- Divider resizing no longer crashes when the window list contains duplicate window IDs.

## [1.2.2] - 2026-12-13

### Fixed

- Snap Groups keep separate layouts on different Spaces.
- Escape cancels TrackFlow pinch and spread gestures before release.
- Divider drags preserve neighboring panes and provide larger grips on flush tiles and four-way intersections.
- Shortcut recording accepts Command chords, resolves duplicates and confirms resets. Imports validate bindings and snapping ranges.
- Display profiles restore on topology changes or multi-display wake, match reopened windows with changed titles and replace same-name saves. Profile and workspace deletion require confirmation.
- Vertical Dock hover zones skip shared edges. Auto-hidden Docks account for icon size, and previews ignore momentum and duplicate scroll events.

## [1.2.1] - 2026-12-13

### Fixed

- Quick Ring stays inside the work area, checks the target before opening, labels the selection and consumes Escape.
- Cmd-Tab shows search text and empty results, accepts digits during search and returns to app view when a temporary search clears.
- Edge Stash skips stale windows, raises individual restores and recovers parked windows after an unexpected exit.
- Modifier-drag respects foreground exclusions and full screen, supports Escape and keeps manual moves out of snap history.
- Workspaces show the active selection, support app pickers and clean renames, and explain Focus access.
- Settings show the version, separate workspaces and snapshots, and expose Snap Groups. Workspace links can be copied and failed routes give feedback.

## [1.2.0] - 2026-12-13

### Wave 1 — Snapping and everyday controls

#### Added

- Snap Island now includes maximize and thirds. Release at the top center to maximize.
- Four-column layouts, three-quarter spans, sixths, ninths, master-and-stack tiling and 10-point adjustments in menus and shortcut settings.
- Module-specific exclusions alongside existing global exclusions, an optional Option gesture gate, and native tiling conflict guidance.
- SwiftPM core tests, universal DMG packaging, optional Developer ID signing and notarization, and a generated Homebrew Cask.

#### Fixed

- Divider drags use a local hit area and save each participating window’s pre-drag frame. Corner snaps take priority over vacant slots.
- The animation setting controls snap previews. Shortcut labels cover punctuation, digits, navigation keys and function keys.
- Reopening Velo restores settings access. Onboarding requests Accessibility registration, display choices show real names, and Cmd-Tab Plus uses the target display width.
- Mission Control reduces idle Accessibility polling and wakes on pointer movement.

### Wave 2 — Power features and automation

- Move or resize windows from anywhere with modifier keys. Choose ultrawide Snap Island layouts and asymmetric tiling presets.
- Save window snapshots per display setup and optionally restore them after wake or a display change. Stash windows at an outer edge and peek at them on demand.
- Search a flat list of windows in Cmd-Tab Plus and pass shortcuts through to virtual machines and remote desktops.
- Trigger layouts, snapshots and Stash through `velo://` links or the bundled command-line helper.

### Wave 3 — Groups and workspaces

- Restore adjacent windows together from Dock Preview or Cmd-Tab Plus. Snap Groups remember divider positions and drop windows moved out of the group.
- Switch named workspaces manually or through optional macOS Focus detection. Each workspace can select display snapshots, an island preset and apps to focus or hide.
- Hold a function key to choose a layout from the quick ring at the pointer.
- Dock Preview can prepare a thumbnail as the pointer approaches the Dock, using the existing 8 MiB cache.

## [1.1.0] - 2026-12-08

### Added

- English and Simplified Chinese interfaces, a system-language option and a language picker in onboarding and settings.

## [1.0.0] - 2026-12-06

Initial public release of Velo, a native macOS window manager built with Swift 6.

### Added

- **Window Snapping & Layouts** — 54 tiling layouts with a unified seam-width model, drag-to-edge/corner snapping with live previews, vacant-slot smart suggestions, the Snap Island floating micro-grid dock, Aero Shake hide/restore for other apps, per-window undo/restore history, Hide-All stacking-order restore, 1-second Esc undo for maximize, and subsequent-execution shortcut cycling.
- **TrackFlow & Split Divider** — trackpad directional gestures on window titlebars with ~1.5 s dwell confirmation, staged pinch close/quit with spread step-back, live 2-way and 4-way center-seam split resizing, and double-click pair swap.
- **Dock Enhancements** — Dock Preview with GPU-backed live thumbnails, per-card close button, click-to-focus, and scroll-to-minimize; Dock Lock anti-drift for multi-display setups with prerequisite checks; Flick Dock quick hide/restore.
- **Command-Tab Plus & Mission Control Pro** — MRU app switcher with per-app live window cards, and Mission Control / App Exposé detection with a hover close button and keyboard-shortcut quit over the hovered target.
- **Native Preferences & Diagnostics** — SwiftUI settings window with eight sections, custom global shortcut recorder with conflict detection, per-app exclusions, JSON configuration import/export, and on-device latency/memory diagnostics.
- **Performance architecture** — dedicated `CFRunLoop` `CGEventTap` thread, lock-free C11 SPSC handoff via `VeloAtomics`, bounded off-tap Accessibility IPC with Chromium/Electron acceleration, and a budgeted 8 MiB `ScreenCaptureKit` thumbnail cache.
- **Developer tooling** — XcodeGen project generation, hostless `VeloCoreTests` unit tests and hot-path micro-benchmarks, and `make`-based build/install workflow.

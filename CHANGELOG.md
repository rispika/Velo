# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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

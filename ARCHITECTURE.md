# Velo — Architecture

Velo is a native macOS 14+ window manager written in Swift 6. It is split into a pure, testable core (`VeloCore`), a small C11 atomics/header library (`VeloAtomics`), a hostless unit-test bundle (`VeloCoreTests`), and a thin AppKit application layer (`Velo`) that adapts system frameworks — `CGEventTap`, Accessibility, `ScreenCaptureKit`, `NSWorkspace` — to the core's contracts.

---

## 1. System Overview

```mermaid
flowchart LR
    subgraph TapThread["Dedicated CFRunLoop Thread (QOS_CLASS_USER_INTERACTIVE)"]
        Tap["CGEventTap (.defaultTap)<br/>EventHub"]
        Router["EventRouter<br/>pure zero-alloc tap reducer"]
        PolicyBuf[("TapPolicy triple buffer<br/>MainActor → Tap")]
        IntentRing[("TapIntent SPSC ring +<br/>coalesced motion slot<br/>Tap → MainActor")]
        PolicyBuf -->|lock-free read| Tap
        Tap -->|evaluates| Router
        Router -->|emits bounded intents| IntentRing
    end

    subgraph Main["MainActor"]
        Coordinator["AppCoordinator"]
        Engine["WindowEngine"]
        IntentRing -->|wake via CFRunLoopSource| Coordinator
        Coordinator -->|publishes snapshot| PolicyBuf
        Coordinator --> Engine
    end

    subgraph Core["VeloCore (pure, no AppKit)"]
        SnapPlanner["SnapPlanner<br/>layouts / vacant slots / seams / reflow"]
        FSM["TrackFlowFSM · AeroShakeDetector<br/>DockLockPolicy"]
        History["WindowHistory"]
        Settings["SettingsStore (UserDefaults + JSON)<br/>Telemetry"]
    end

    subgraph Adapters["VeloApp Adapters"]
        AX["AXExecutor<br/>8-stripe off-tap AX IPC"]
        Thumb["ThumbnailCache<br/>8 MiB GPU budget"]
        Index["WindowIndex · DisplayCache<br/>HotKeyCenter"]
    end

    Modules["Feature Modules<br/>Snapping · TrackFlow · Dock<br/>CommandTab · MissionControl"]

    Engine --> SnapPlanner
    Engine --> FSM
    Engine --> History
    Engine --> AX
    Engine --> Thumb
    Engine --> Index
    Coordinator --> Modules
    Modules --> Settings
```

Data flows in one direction: raw HID events enter the tap thread, are evaluated by `EventRouter` against the latest `TapPolicy` triple-buffer snapshot without allocation or IPC, cross a lock-free SPSC ring to the main actor, and are executed by `WindowEngine` and the feature modules using pure `VeloCore` reducers and `SnapPlanner`. Feature modules never touch the tap thread directly.

---

## 2. Performance & Concurrency Laws

These invariants are architectural requirements, not guidelines.

### 2.1 Quartz Global Coordinate Law

Every rectangle inside `VeloCore` — `DisplaySnapshot`, `WindowDescriptor`, `PlacementPlan`, `InputSample`, `TapPolicy` — uses **Quartz Global Screen Coordinates** (origin at the primary display's top-left, `+X` right, `+Y` down).

- AX (`kAXPositionAttribute`) and `CGEvent.location` are already Quartz top-left coordinates. **AX positions are never flipped.**
- Conversion between Quartz and AppKit happens **only** at the `NSWindow` / `NSScreen` boundary via `ScreenGeometry.quartzToAppKit(_:appKitFlipY:)` / `appKitToQuartz(_:appKitFlipY:)`.

### 2.2 Zero-Stall Dedicated `CGEventTap`

`EventHub` runs a `.defaultTap` on a dedicated `CFRunLoop` thread at `QOS_CLASS_USER_INTERACTIVE`, so main-thread UI stalls can never trigger `tapDisabledByTimeout`.

On the normal event hot path, `EventHub` invokes `EventRouter` with **no allocation, no locking, no actor hop, no AX IPC, and no `CGWindowListCopyWindowInfo`**, reading the latest `TapPolicy` snapshot and emitting bounded intents.

Automatic recovery is built in: on `.tapDisabledByTimeout` or `.tapDisabledByUserInput` (off the normal hot path), the tap is re-enabled with synchronized tap-port access, generation invalidation, and a telemetry counter increment.

### 2.3 Lock-Free Atomic Handoff (`VeloAtomics`)

`VeloAtomics` is a header-only C11 library (`Sources/VeloAtomics/include/VeloAtomics.h`) providing acquire/release atomics, a triple buffer, and a bounded SPSC ring connecting the tap thread and the main actor:

- **MainActor → Tap**: a generation-tagged `TapPolicy` **triple buffer** (display bounds, Dock Lock reveal strips, feature flags, Cmd-Tab/TrackFlow eligibility) so the tap thread always reads a consistent snapshot without locks.
- **Tap → MainActor**: a bounded `TapIntent` **SPSC ring** plus a coalesced motion slot, followed by a wake signal (`CFRunLoopSourceSignal`) on the main run loop.

Single-producer/single-consumer handoff avoids CAS loops and lock contention on the hot path.

### 2.4 Bounded Off-Tap `AXExecutor`

All Accessibility work happens off the tap thread:

- `AXUIElementSetMessagingTimeout(el, 0.15)` bounds every IPC call.
- Attributes are fetched in batches via `AXUIElementCopyMultipleAttributeValues`.
- Chromium/Electron apps get a temporary `AXEnhancedUserInterface` bypass, always restored via `defer` with readback verification.
- Window moves use quantized `size → position → size` writes with verified-write history commits.
- Commands are striped across 8 PID-hashed serial queues, limiting the blast radius of a hung application without spawning unbounded threads.

### 2.5 Budgeted 8 MiB GPU `ThumbnailCache`

`ThumbnailCache` is shared single-flight across Dock Preview and Command-Tab Plus (Mission Control Pro uses macOS's native Mission Control scene thumbnails):

- One shared `SCShareableContent` refresh feeds all consumers.
- `SCScreenshotManager` captures at target output pixel size with at most 2 concurrent captures.
- A strict 8 MiB decoded cache budget with generation-based cancellation, memory-pressure eviction, and graceful app-icon fallback when Screen Recording permission is not granted.

---

## 3. Target & Module Map

| Target | Type | Role |
|---|---|---|
| `VeloAtomics` | C11 header (`Sources/VeloAtomics/include/`) | Lock-free SPSC ring + acquire/release atomics; consumed via `SWIFT_INCLUDE_PATHS` and `module.modulemap`, not a separate build target. |
| `VeloCore` | `library.static`, Swift 6, macOS 14+ | Pure geometry, layouts, tiling/vacant-slot/seam/reflow planning, lock-free ring wrapper, TrackFlow/Drag/AeroShake/DockLock/CmdTab reducers, history, settings (`UserDefaults` + JSON import/export), telemetry. No AppKit. |
| `VeloCoreTests` | `bundle.unit-test`, hostless | Unit tests plus hot-path micro-benchmarks. No `TEST_HOST`, no GUI or permission prompts. |
| `Velo` | `application` (`LSUIElement` agent), macOS 14+ | Thin AppKit adapters (`EventHub`, `AXExecutor`, `ThumbnailCache`, `WindowIndex`, `DisplayCache`, `HotKeyCenter`) + five feature modules + Settings/MenuBar/Onboarding UI. |

Feature modules under `Sources/VeloApp/Modules/`:

- **Snapping** — `DragSnapCoordinator`, `SnapIslandController`, `OverlayPanel`
- **TrackFlow** — `TrackFlowCoordinator`, `TrackFlowHUD`, `SplitDividerController`
- **Dock** — `DockPreviewController`, `DockLockController`, `FlickDockController`, `DockInspector`
- **CommandTab** — `CommandTabPlusController`
- **MissionControl** — `MissionControlProController`

---

## 4. Key Core Contracts (`Sources/VeloCore/`)

### `Geometry/ScreenGeometry.swift`

`DisplayInfo` and `DisplaySnapshot`. A snapshot carries three rects per display — `bounds`, `visibleFrame`, and `workArea` — plus `safeFrame`, `auxiliaryTopLeft`, `auxiliaryTopRight`, `backingScale`, `uuid`, `dockEdge`, `stageManagerSide`, and a directional multi-display neighbor resolver. This is the single source of truth for all placement math.

### `Geometry/SnapLayout.swift`

`NormalizedRect` — a fractional rect inside `workArea` that resolves to pixel-snapped Quartz frames using **one shared seam width** (`gap`): outer borders get the full gap, internal seams get `gap` total. `LayoutID` defines all **54** tiling layouts (halves, thirds, fourths, sixths, eighths, ninths) with stable raw values for persistence, a `cycleSequence` table for subsequent-execution hotkey cycling, and `AutoTilePreset` (two columns, three columns, master-and-stack, quad grid) for multi-window auto-tiling.

### `Windowing/TilingEngine.swift`

`WindowID`, `AppInstanceID`, `WindowCapabilities`, `WindowState`, `WindowDescriptor`, `TileGroup`, `TileSeam` (2-way and 4-way center divider), `SnapAction`, `WindowCommand`, `PlacementPlan`, and `SnapPlanner` — the pure planner for layouts, vacant-slot suggestions, pair swaps, seam resize, close reflow, and cross-display transfer. It produces plans; it never performs AX calls.

### `Windowing/WindowHistory.swift`

Per-window pre-snap frame ring buffer, a 1-second maximize Esc-undo entry, and a Hide-All stacking-order restore stack.

### `Events/InputContracts.swift`

`InputSample`, `TapPolicy`, `TapState`, `TapOutput`, `TapDisposition`, `TapIntent`, and `EventRouter` — a pure, zero-allocation reducer evaluated inside the tap callback. It handles Cmd-Tab interception, TrackFlow gesture ownership, Dock Lock reveal-edge clamping with hysteresis, and drag/AeroShake motion tracking.

### `Modules/TrackFlowFSM.swift`

Pure state machine for TrackFlow: directional sequences change selection before lift-off, straight-down minimizes, spread maximizes, staged pinch executes close-then-quit with spread step-back, ~1.5 s dwell confirms a held selection, and Esc cancels/undoes. Wheel input uses phase-less idle debounce.

### `Modules/AeroShakeDetector.swift`

Pure direction-reversal physics detector plus a drag-translation vs. resize discriminator.

### `Modules/DockLockPolicy.swift`

Pure reveal-edge clamp and hysteresis math plus the prerequisite model (bottom Dock, auto-hide off, separate Spaces on).

### `Config/SettingsStore.swift`

Type-safe `VeloConfiguration` with per-app `ExclusionStore`, `ShortcutBinding` action map with conflict detection, and JSON import/export for one-click configuration portability.

### `Config/Telemetry.swift`

Lock-free atomic callback-latency histogram (µs buckets), tap-disable counter, thumbnail cache hit/miss counters, and an RSS memory sampler — surfaced live in Settings → Performance & Diagnostics.

---

## 5. Build Targets

The project is generated by [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml`:

```sh
make generate   # generate .build/Velo.xcodeproj from project.yml
make test       # build & run VeloCoreTests (Release)
make build      # Release build of the Velo app
make install    # Release build → /Applications/Velo.app
make clean      # remove .build/
```

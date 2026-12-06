# Contributing to Velo

Thanks for your interest. Velo is a performance-critical macOS window manager; contributions should respect its engineering constraints.

## Prerequisites

- macOS 14+
- Xcode 16+ (Swift 6 toolchain)
- XcodeGen — `brew install xcodegen`

## Quick Start

```sh
make generate   # generate .build/Velo.xcodeproj from project.yml
make build      # Release build of the Velo scheme
make test       # run VeloCoreTests (Release, hostless unit tests)
make install    # build Release and install to /Applications/Velo.app
make clean      # remove .build/
```

To open the project in Xcode, run `xcodegen generate && open Velo.xcodeproj`.

## Architecture

See [ARCHITECTURE.md](ARCHITECTURE.md) — it is the frozen engineering contract. In short:

- **`VeloCore`** — pure logic: geometry (Quartz global coordinates), snapping/tile planner, history, settings, lock-free SPSC rings, TrackFlow/AeroShake/DockLock/Cmd-Tab reducers, telemetry. No AppKit, no AX, no event taps.
- **`VeloAtomics`** — C11 lock-free atomic primitives shared by core and tap paths.
- **`VeloApp`** — thin adapters and UI: AppKit, Accessibility API, ScreenCaptureKit, `CGEventTap`, plus feature modules and Settings/MenuBar/Onboarding.
- **`VeloCoreTests`** — hostless unit tests and micro-benchmarks (no `TEST_HOST`, no GUI or permission prompts).

## Engineering Rules

- **Quartz Global Coordinate Law**: every rect in `VeloCore` uses Quartz global screen coordinates (origin at primary display top-left, `+X` right, `+Y` down). Convert to AppKit coordinates **only** at the `NSWindow`/`NSScreen` boundary. Never flip AX positions — AX is already Quartz top-left.
- **Zero-stall event tap**: inside the `CGEventTap` callback there must be **no allocations, no locks, no actor hops, no AX IPC, and no `CGWindowListCopyWindowInfo`**. All heavy work happens off-tap on bounded executors.
- **Zero Swift compiler warnings**: Swift 6 — the build must remain free of Swift compiler warnings. Fix warnings you introduce; don't suppress them.
- Keep platform-specific code in `VeloApp`; `VeloCore` must stay pure and hostless-testable.

## Commit Messages

Use [Conventional Commits](https://www.conventionalcommits.org/):

```
feat(snapping): add vacant-slot placement suggestions
test(trackflow): cover spread-to-quit phase transitions
fix(tap): recover from tapDisabledByTimeout with generation bump
```

Types: `feat`, `fix`, `perf`, `refactor`, `test`, `docs`, `chore`.

## Pull Requests

- Keep PRs focused; one logical change per PR.
- Ensure `make build` and `make test` pass with zero Swift compiler warnings.
- Link related issues (`Closes #123`).
- New features that touch the tap hot path or AX adapters require justification of the performance budget.

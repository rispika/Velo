import Cocoa
import VeloCore

/// Unified `@MainActor` execution engine shared by all feature modules and UI.
/// Owns `WindowHistory`, delegates pure geometry to `SnapPlanner`, and dispatches I/O off-main to `AXExecutor`.
@MainActor
public final class WindowEngine {
    public static let shared = WindowEngine()

    public private(set) var history = WindowHistory()
    public var onMaximizeUndoAvailabilityChanged: (() -> Void)?

    private var maximizeUndoTimer: Timer?

    private init() {}

    /// Current display topology snapshot (O(1) cached).
    public var displays: DisplaySnapshot { DisplayCache.shared.snapshot }

    /// Active maximize undo entry (nil if expired or absent).
    public var activeMaximizeUndo: WindowHistory.MaximizeUndoEntry? {
        guard let entry = history.maximizeUndo else { return nil }
        return ProcessInfo.processInfo.systemUptime <= entry.deadline ? entry : nil
    }

    public var hasRecentMaximizeUndo: Bool { activeMaximizeUndo != nil }

    /// Trigger gentle tactile feedback when haptics are enabled.
    public func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        guard SettingsStore.shared.config.hapticsEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Compute a preview frame in Quartz coordinates for `action` on `target` without mutating any window.
    public func previewPlan(
        action: SnapAction,
        target: WindowDescriptor,
        preferredDisplayID: CGDirectDisplayID? = nil
    ) -> PlacementPlan? {
        let cfg = SettingsStore.shared.config
        return SnapPlanner.plan(
            action: action,
            target: target,
            displays: displays,
            gap: CGFloat(cfg.snapMargin),
            history: history.snapshot,
            preferredDisplayID: preferredDisplayID
        )
    }

    /// Apply a pre-planned `PlacementPlan` off-main via per-PID striped `AXExecutor` and commit verified history.
    @discardableResult
    public func commit(plan: PlacementPlan) async -> Bool {
        let verified = await AXExecutor.shared.applyAsync(plan: plan)
        guard !verified.isEmpty else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        var maximized = false
        for (wid, before, after, isMax) in verified {
            if plan.placements.first(where: { $0.windowID == wid })?.recordHistory ?? true {
                history.recordVerifiedSnap(
                    windowID: wid,
                    previousFrame: before,
                    appliedFrame: after,
                    isMaximize: isMax,
                    now: now
                )
            }
            if isMax { maximized = true }
        }
        if maximized {
            armMaximizeUndoWindow()
        }
        performHaptic(.alignment)
        return true
    }

    /// Plan & execute a `SnapAction` on `target` (or the currently focused window if `target == nil`).
    @discardableResult
    public func execute(
        action: SnapAction,
        on target: WindowDescriptor? = nil,
        preferredDisplayID: CGDirectDisplayID? = nil
    ) async -> Bool {
        let snap = DisplayCache.shared.snapshot
        let resolvedTarget: WindowDescriptor?
        if let target {
            resolvedTarget = target
        } else {
            resolvedTarget = await AXExecutor.shared.run {
                AXExecutor.shared.focusedWindow(displays: snap)
            }
        }
        guard let win = resolvedTarget else { return false }
        guard !SettingsStore.shared.isExcluded(bundleID: win.owner.bundleID) else { return false }
        if SettingsStore.shared.config.excludeFullscreen && win.state.isFullscreen { return false }

        if case .restore = action {
            guard let frame = history.popRestoreFrame(for: win.id) else { return false }
            let dst = snap.display(for: frame)?.id ?? snap.primaryID
            let plan = PlacementPlan(
                generation: snap.generation,
                placements: [WindowPlacement(windowID: win.id, targetFrame: frame, targetDisplayID: dst, recordHistory: false)]
            )
            return await commit(plan: plan)
        }

        guard let plan = previewPlan(action: action, target: win, preferredDisplayID: preferredDisplayID) else {
            return false
        }
        return await commit(plan: plan)
    }

    /// Execute a `WindowCommand`. For `.close`, captures any tiled siblings first and reflows only after confirmed disappearance!
    @discardableResult
    public func executeCommand(_ command: WindowCommand, allowReflow: Bool = true) async -> Bool {
        switch command {
        case .toggleHideAll:
            return toggleHideAll()

        case .close(let wid):
            let snap = displays
            let gap = CGFloat(SettingsStore.shared.config.snapMargin)
            let preCloseSiblings: (display: DisplayInfo, siblings: [WindowDescriptor])?
            if allowReflow {
                preCloseSiblings = await AXExecutor.shared.run {
                    let visible = WindowIndex.shared.visibleWindows(displays: snap)
                    guard let target = visible.first(where: { $0.id == wid }),
                          let did = target.displayID,
                          let display = snap.display(withID: did) else { return nil }
                    let seams = SnapPlanner.detectSeams(on: display, windows: visible, gap: gap)
                    let tiledIDs = Set(seams.flatMap { $0.leftOrTopWindows + $0.rightOrBottomWindows + $0.quadWindows })
                    guard tiledIDs.contains(wid) else { return nil }
                    let remaining = visible.filter { tiledIDs.contains($0.id) && $0.id != wid }
                    return remaining.isEmpty ? nil : (display, remaining)
                }
            } else {
                preCloseSiblings = nil
            }

            let sent = await AXExecutor.shared.runForApp(pid: wid.pid) {
                AXExecutor.shared.execute(.close(wid))
            }
            guard sent else { return false }

            if let group = preCloseSiblings {
                Task { @MainActor [weak self] in
                    await self?.reflowAfterConfirmedClose(closedID: wid, display: group.display, remaining: group.siblings)
                }
            }
            return true

        case .minimize(let id), .unminimize(let id), .focus(let id), .toggleNativeFullscreen(let id):
            return await AXExecutor.shared.runForApp(pid: id.pid) {
                AXExecutor.shared.execute(command)
            }

        case .quitApp(let app), .hideApp(let app), .hideOtherApps(let app):
            return await AXExecutor.shared.runForApp(pid: app.pid) {
                AXExecutor.shared.execute(command)
            }
        }
    }

    /// Wait up to ~900ms for confirmed disappearance (respecting save sheets) before reflowing surviving tiled group.
    private func reflowAfterConfirmedClose(
        closedID: WindowID,
        display: DisplayInfo,
        remaining: [WindowDescriptor]
    ) async {
        var confirmedGone = false
        for _ in 0..<6 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            let state = await AXExecutor.shared.runForApp(pid: closedID.pid) {
                AXExecutor.shared.checkWindowExistence(closedID)
            }
            if state == .missing {
                confirmedGone = true
                break
            }
        }
        guard confirmedGone else { return }
        let snap = displays
        guard let currentDisplay = snap.display(withID: display.id) else { return }
        let gap = CGFloat(SettingsStore.shared.config.snapMargin)
        let currentVisible = await AXExecutor.shared.run {
            WindowIndex.shared.visibleWindows(displays: snap)
        }
        let survivingIDs = Set(remaining.map(\.id))
        let stillAlive = currentVisible.filter { survivingIDs.contains($0.id) }
        guard let plan = SnapPlanner.planReflow(
            remaining: stillAlive,
            display: currentDisplay,
            gap: gap,
            generation: snap.generation,
            preferMasterAndStackForThree: true
        ) else { return }
        _ = await commit(plan: plan)
    }

    /// Execute a global shortcut action (layouts, quick actions, multi-window auto-tile).
    public func executeShortcut(_ action: ShortcutActionID) {
        let cfg = SettingsStore.shared.config
        let cycle = cfg.subsequentCycleEnabled

        Task { @MainActor in
            switch action {
            case .leftHalf:          _ = await execute(action: .layout(.leftHalf, allowCycle: cycle))
            case .rightHalf:         _ = await execute(action: .layout(.rightHalf, allowCycle: cycle))
            case .topHalf:           _ = await execute(action: .layout(.topHalf, allowCycle: cycle))
            case .bottomHalf:        _ = await execute(action: .layout(.bottomHalf, allowCycle: cycle))
            case .centerHalf:        _ = await execute(action: .layout(.centerHalf, allowCycle: cycle))
            case .maximize:          _ = await execute(action: .layout(.maximize, allowCycle: cycle))
            case .almostMaximize:    _ = await execute(action: .layout(.almostMaximize, allowCycle: false))
            case .maximizeHeight:    _ = await execute(action: .layout(.maximizeHeight, allowCycle: false))
            case .center:            _ = await execute(action: .layout(.center, allowCycle: cycle))
            case .restore:           _ = await execute(action: .restore)
            case .firstThird:        _ = await execute(action: .layout(.firstThird, allowCycle: false))
            case .centerThird:       _ = await execute(action: .layout(.centerThird, allowCycle: false))
            case .lastThird:         _ = await execute(action: .layout(.lastThird, allowCycle: false))
            case .firstTwoThirds:    _ = await execute(action: .layout(.firstTwoThirds, allowCycle: false))
            case .lastTwoThirds:     _ = await execute(action: .layout(.lastTwoThirds, allowCycle: false))
            case .topLeftQuarter:    _ = await execute(action: .layout(.topLeftQuarter, allowCycle: false))
            case .topRightQuarter:   _ = await execute(action: .layout(.topRightQuarter, allowCycle: false))
            case .bottomLeftQuarter: _ = await execute(action: .layout(.bottomLeftQuarter, allowCycle: false))
            case .bottomRightQuarter:_ = await execute(action: .layout(.bottomRightQuarter, allowCycle: false))
            case .nextDisplay:       _ = await execute(action: .moveDisplayOffset(1))
            case .previousDisplay:   _ = await execute(action: .moveDisplayOffset(-1))
            case .makeLarger:        _ = await execute(action: .scale(delta: 40))
            case .makeSmaller:       _ = await execute(action: .scale(delta: -40))
            case .autoTileTwo:       _ = await autoTile(.twoColumns)
            case .autoTileThree:     _ = await autoTile(.threeColumns)
            case .autoTileQuad:      _ = await autoTile(.quadGrid)
            case .hideAllWindows:    _ = toggleHideAll()
            case .hideOtherWindows:
                if let front = NSWorkspace.shared.frontmostApplication {
                    let keep = WindowIndex.shared.appInstance(for: front)
                    _ = await executeCommand(.hideOtherApps(except: keep))
                }
            case .closeWindow:
                let snap = displays
                if let win = await AXExecutor.shared.run({ AXExecutor.shared.focusedWindow(displays: snap) }) {
                    _ = await executeCommand(.close(win.id))
                }
            case .quitApp:
                if let front = NSWorkspace.shared.frontmostApplication {
                    _ = await executeCommand(.quitApp(WindowIndex.shared.appInstance(for: front)))
                }
            }
        }
    }

    /// One-click multi-window auto-tile on the active display (+20% feature).
    @discardableResult
    public func autoTile(_ preset: AutoTilePreset) async -> Bool {
        let snap = DisplayCache.shared.refresh()
        let visible = await AXExecutor.shared.run {
            WindowIndex.shared.visibleWindows(displays: snap)
        }
        guard let lead = visible.first,
              let displayID = lead.displayID ?? snap.primary?.id else { return false }
        let onDisplay = visible.filter {
            $0.displayID == displayID
                && !SettingsStore.shared.isExcluded(bundleID: $0.owner.bundleID)
                && !$0.state.isFullscreen
        }
        guard let plan = SnapPlanner.plan(
            action: .autoTile(preset, windows: onDisplay),
            target: lead,
            displays: snap,
            gap: CGFloat(SettingsStore.shared.config.snapMargin),
            preferredDisplayID: displayID
        ) else { return false }
        return await commit(plan: plan)
    }

    /// Consume 1-second Maximize Esc-undo if eventTimestamp is inside `[committedAt, deadline]` and matches `undoID`.
    public func tryMaximizeUndo(now: TimeInterval, undoID: UInt64? = nil) async -> Bool {
        guard let (wid, prevFrame) = history.consumeMaximizeUndo(now: now, undoID: undoID) else { return false }
        onMaximizeUndoAvailabilityChanged?()
        let snap = displays
        let dst = snap.display(for: prevFrame)?.id ?? snap.primaryID
        let plan = PlacementPlan(
            generation: snap.generation,
            placements: [WindowPlacement(windowID: wid, targetFrame: prevFrame, targetDisplayID: dst, recordHistory: false)]
        )
        return await commit(plan: plan)
    }

    /// Aero Shake toggle: hides all other visible apps on shake 1, restores them in original order on shake 2.
    public func toggleAeroShake(keeping keepApp: AppInstanceID) {
        let saved = history.popAeroShakeHidden()
        if !saved.isEmpty {
            for appID in saved.reversed() {
                NSRunningApplication(processIdentifier: appID.pid)?.unhide()
            }
            NSRunningApplication(processIdentifier: keepApp.pid)?.activate(options: [])
            performHaptic(.generic)
            return
        }

        let visible = WindowIndex.shared.visibleWindows(displays: displays)
        var seen = Set<pid_t>([keepApp.pid])
        var toHide: [AppInstanceID] = []
        for w in visible where !seen.contains(w.owner.pid) {
            seen.insert(w.owner.pid)
            if let app = NSRunningApplication(processIdentifier: w.owner.pid), !app.isHidden {
                if app.hide() {
                    toHide.append(w.owner)
                }
            }
        }
        if !toHide.isEmpty {
            history.setAeroShakeHidden(toHide)
            performHaptic(.generic)
        }
    }

    /// Hide All toggle: hides all visible regular apps and restores them in original stacking order on second trigger.
    @discardableResult
    public func toggleHideAll() -> Bool {
        let saved = history.popHideAllStack()
        if !saved.isEmpty {
            for appID in saved.reversed() {
                NSRunningApplication(processIdentifier: appID.pid)?.unhide()
            }
            if let top = saved.first {
                NSRunningApplication(processIdentifier: top.pid)?.activate(options: [])
            }
            return true
        }

        let visible = WindowIndex.shared.visibleWindows(displays: displays)
        var seen = Set<pid_t>()
        var hidden: [AppInstanceID] = []
        for w in visible where !seen.contains(w.owner.pid) {
            seen.insert(w.owner.pid)
            if let app = NSRunningApplication(processIdentifier: w.owner.pid),
               app.activationPolicy == .regular, !app.isHidden {
                if app.hide() {
                    hidden.append(w.owner)
                }
            }
        }
        if !hidden.isEmpty {
            history.setHideAllStack(hidden)
            return true
        }
        return false
    }

    /// Unsnap-on-drag helper: if the dragged window is currently at its snapped size, restore its pre-snap size.
    public func tryUnsnapOnDrag(window: WindowDescriptor, pointerQuartz: CGPoint) async -> Bool {
        guard SettingsStore.shared.config.unsnapOnDragEnabled,
              let current = window.frame,
              history.isWindowSnapped(window.id, currentSize: current.size),
              let original = history.popRestoreFrame(for: window.id) else {
            return false
        }
        let restored = CGRect(
            x: (pointerQuartz.x - original.width * 0.5).rounded(),
            y: max(current.minY, pointerQuartz.y - 16).rounded(),
            width: original.width,
            height: original.height
        )
        let dst = displays.display(containing: pointerQuartz)?.id ?? displays.primaryID
        let plan = PlacementPlan(
            generation: displays.generation,
            placements: [WindowPlacement(windowID: window.id, targetFrame: restored, targetDisplayID: dst, recordHistory: false)]
        )
        return await commit(plan: plan)
    }

    /// Shared vacant-slot lookup for Edge Snap, Snap Island, and TrackFlow.
    public func vacantSlots(on display: DisplayInfo, excluding targetID: WindowID?) async -> [VacantSlot] {
        let snap = displays
        let gap = CGFloat(SettingsStore.shared.config.snapMargin)
        let visible = await AXExecutor.shared.run {
            WindowIndex.shared.visibleWindows(displays: snap)
        }
        return SnapPlanner.vacantSlots(on: display, visibleWindows: visible, excluding: targetID, gap: gap)
    }

    private func armMaximizeUndoWindow() {
        maximizeUndoTimer?.invalidate()
        onMaximizeUndoAvailabilityChanged?()
        maximizeUndoTimer = Timer.scheduledTimer(withTimeInterval: 1.05, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.history.clearMaximizeUndo()
                self?.onMaximizeUndoAvailabilityChanged?()
            }
        }
    }
}

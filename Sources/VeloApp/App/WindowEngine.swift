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
    private var cursorWarpTask: Task<Void, Never>?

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

    func recordDrag(_ id: WindowID, from before: CGRect) {
        history.recordDrag(windowID: id, previousFrame: before)
        AppCoordinator.shared.publishTapPolicy()
    }

    public func beginDividerResize(_ plan: PlacementPlan, windows: [WindowDescriptor]) {
        history.beginDividerResize(plan, windows: windows)
    }

    /// Apply a pre-planned `PlacementPlan` off-main via per-PID striped `AXExecutor` and commit verified history.
    @discardableResult
    public func commit(plan: PlacementPlan, byDivider: Bool = false, requireAll: Bool = false) async -> Bool {
        if SafeModeController.shared.enabled && plan.placements.contains(where: {
            PowerController.shared.isProtected($0.windowID)
        }) { return false }
        let verified = await AXExecutor.shared.applyAsync(plan: plan)
        guard !verified.isEmpty else { return false }
        if requireAll && (verified.count != plan.placements.count || verified.contains(where: { result in
            guard let target = plan.placements.first(where: { $0.windowID == result.0 })?.targetFrame else { return true }
            let actual = result.2
            return abs(actual.minX - target.minX) > 3 || abs(actual.minY - target.minY) > 3 ||
                abs(actual.width - target.width) > 3 || abs(actual.height - target.height) > 3
        })) {
            let rollback = verified.map { id, frame, _, _ in
                WindowPlacement(windowID: id, targetFrame: frame, targetDisplayID: displays.display(for: frame)?.id
                    ?? displays.primaryID, recordHistory: false)
            }
            _ = await AXExecutor.shared.applyAsync(plan: PlacementPlan(generation: displays.generation, placements: rollback))
            SnapGroupController.shared.placed(Set(verified.map { $0.0 }), byDivider: false)
            return false
        }
        SnapGroupController.shared.placed(Set(verified.map { $0.0 }), byDivider: byDivider)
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
        scope: ExclusionScope = .snapping,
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
        guard let win = resolvedTarget, !SafeModeController.shared.protects(win) else { return false }
        guard !SettingsStore.shared.isExcluded(bundleID: win.owner.bundleID, in: scope) else { return false }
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
        let excluded = SettingsStore.shared.excludedBundleIDSet(for: .snapping)
        guard !stillAlive.contains(where: { excluded.contains($0.owner.bundleID) }) else { return }
        guard let plan = SnapPlanner.planReflow(
            remaining: stillAlive,
            display: currentDisplay,
            gap: gap,
            generation: snap.generation,
            preferMasterAndStackForThree: true
        ) else { return }
        _ = await commit(plan: plan)
    }

    /// Execute a global shortcut action (layouts, quick actions, multi-window auto-tile,
    /// physical multi-display window moves, batch screen migration, and perspective focus).
    public func executeShortcut(_ action: ShortcutActionID) {
        let cfg = SettingsStore.shared.config
        guard cfg.shortcutEnabled(action) else { return }
        let cycle = cfg.subsequentCycleEnabled

        Task { @MainActor in
            if let snap = action.snapAction(cycle: cycle) {
                _ = await execute(action: snap)
                return
            }
            if let preset = action.tilePreset {
                _ = await autoTile(preset)
                return
            }
            switch action {
            case .toggleSafeMode: SafeModeController.shared.set(.toggle)
            case .groupNextDisplay, .groupPreviousDisplay:
                await SnapGroupController.shared.transferGroup(containing: nil, direction: action == .groupNextDisplay ? 1 : -1)
            case .nextWorkspace: WorkspaceController.shared.next()
            case .previousWorkspace: WorkspaceController.shared.previous()
            case .moveScreenWindowsDisplayLeft: await performMoveScreenWindows(direction: .left)
            case .moveScreenWindowsDisplayRight: await performMoveScreenWindows(direction: .right)
            case .swapDisplayWindows: await performSwapDisplayWindows()
            case .focusDisplayLeft: await performFocusDisplay(direction: .left)
            case .focusDisplayRight: await performFocusDisplay(direction: .right)
            case .focusDisplayUp: await performFocusDisplay(direction: .up)
            case .focusDisplayDown: await performFocusDisplay(direction: .down)
            case .stashLeft: await PowerController.shared.run(.stash(.left))
            case .stashRight: await PowerController.shared.run(.stash(.right))
            case .stashBottom: await PowerController.shared.run(.stash(.bottom))
            case .peek: await PowerController.shared.run(.peek)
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
            default: assertionFailure("Unmapped shortcut")
            }
        }
    }

    // MARK: - Multi-display window actions & perspective focus

    /// Resolve the active display from the focused window, falling back to pointer position.
    private func activeDisplay(in snapshot: DisplaySnapshot) async -> DisplayInfo? {
        if let focused = await AXExecutor.shared.run({ AXExecutor.shared.focusedWindow(displays: snapshot) }),
           let frame = focused.frame,
           let display = snapshot.display(for: frame) {
            return display
        }
        let pointer = ScreenGeometry.appKitToQuartz(NSEvent.mouseLocation, appKitFlipY: snapshot.appKitFlipY)
        return snapshot.display(containing: pointer) ?? snapshot.primary
    }

    /// Standard visible windows across all displays, omitting excluded bundles and full-screen windows.
    private func standardVisibleWindows(in snapshot: DisplaySnapshot) async -> [WindowDescriptor] {
        await AXExecutor.shared.run {
            WindowIndex.shared.visibleWindows(displays: snapshot).filter { window in
                window.state.isVisible && !window.state.isMinimized && !window.state.isFullscreen
                    && !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID, in: .snapping)
            }
        }
    }

    private func performMoveScreenWindows(direction: CardinalDirection) async {
        let snap = displays
        guard let current = await activeDisplay(in: snap) else { return }
        let windows = await standardVisibleWindows(in: snap)
        guard let plan = DisplayNavigation.planMoveScreenWindows(
            windows, from: current.id, direction: direction, displays: snap
        ) else { return }
        _ = await commit(plan: plan)
    }

    private func performSwapDisplayWindows() async {
        let snap = displays
        guard snap.displays.count > 1, let current = await activeDisplay(in: snap) else { return }
        let windows = await standardVisibleWindows(in: snap)
        guard let plan = DisplayNavigation.planSwapWithNextDisplay(
            windows, from: current.id, displays: snap
        ) else { return }
        _ = await commit(plan: plan)
    }

    private func performFocusDisplay(direction: CardinalDirection) async {
        let snap = displays
        guard let current = await activeDisplay(in: snap),
              let destination = DisplayNavigation.adjacentDisplay(
                from: current, in: snap.displays, direction: direction
              ) else { return }

        // Frontmost standard visible window on the destination display in front-to-back order.
        let target = await AXExecutor.shared.run {
            WindowIndex.shared.visibleWindows(displays: snap).first { window in
                guard window.state.isVisible, !window.state.isMinimized,
                      let frame = window.frame else { return false }
                if let displayID = window.displayID { return displayID == destination.id }
                return snap.display(for: frame)?.id == destination.id
            }
        }

        if let target {
            _ = await executeCommand(.focus(target.id))
        }

        guard SettingsStore.shared.config.warpCursorOnDisplayFocus else { return }
        let focusPoint: CGPoint
        if let frame = target?.frame, frame.width > 0, frame.height > 0 {
            focusPoint = CGPoint(x: frame.midX, y: frame.midY)
        } else {
            focusPoint = CGPoint(x: destination.workArea.midX, y: destination.workArea.midY)
        }
        warpCursor(to: focusPoint, within: destination.bounds)
    }

    /// Gently glide the pointer to the focused window (or display center), clamped to the target display.
    private func warpCursor(to point: CGPoint, within bounds: CGRect) {
        let clamped = CGPoint(
            x: ScreenGeometry.clamp(point.x, min: bounds.minX + 1, max: max(bounds.minX + 1, bounds.maxX - 1)),
            y: ScreenGeometry.clamp(point.y, min: bounds.minY + 1, max: max(bounds.minY + 1, bounds.maxY - 1))
        )
        guard clamped.x.isFinite, clamped.y.isFinite else { return }
        cursorWarpTask?.cancel()
        let start = CGEvent(source: nil)?.location ?? clamped
        if hypot(clamped.x - start.x, clamped.y - start.y) < 2 {
            CGWarpMouseCursorPosition(clamped)
            return
        }
        cursorWarpTask = Task { @MainActor in
            let steps = 10
            for step in 1...steps {
                guard !Task.isCancelled else { return }
                let t = Double(step) / Double(steps)
                let eased = t * t * (3 - 2 * t)
                let p = CGPoint(
                    x: start.x + (clamped.x - start.x) * eased,
                    y: start.y + (clamped.y - start.y) * eased
                )
                CGWarpMouseCursorPosition(p)
                if step < steps {
                    try? await Task.sleep(nanoseconds: 8_000_000)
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
        let eligible = visible.filter { !PowerController.shared.isStashed($0.id) &&
            !SafeModeController.shared.protects($0) && !$0.state.isFullscreen &&
            !SettingsStore.shared.isExcluded(bundleID: $0.owner.bundleID, in: .snapping) }
        guard let lead = eligible.first,
              let displayID = lead.displayID ?? snap.primary?.id else { return false }
        let onDisplay = eligible.filter { $0.displayID == displayID }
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

import Cocoa
import VeloCore

/// Drag lifecycle coordinator for Edge Snap + Snap Island + Aero Shake.
///
/// Pipeline: `.mouseDown` captures the topmost window off-tap → coalesced drag motions
/// are frame-probed at ≤30Hz and classified by `DragClassifier` (resize / text-selection
/// drags are rejected) → confirmed `.windowMove` drives island/edge preview → `.mouseUp`
/// commits the pending `SnapAction` through `WindowEngine`.
@MainActor
public final class DragSnapCoordinator {
    public static let shared = DragSnapCoordinator()

    private static let probeInterval: TimeInterval = 1.0 / 30.0
    private static let vacantTTL: TimeInterval = 0.6
    /// Extra hysteresis before trusting a `.nonWindow` verdict (window-server frame lag).
    private static let nonWindowStrikesRequired = 2

    private enum Phase {
        case idle
        case capturing
        case tracking
        case confirmed
    }

    private var phase: Phase = .idle
    private var captureSeq: UInt64 = 0
    private var probeSeq: UInt64 = 0
    private var probeInFlight = false
    private var lastProbeAt: TimeInterval = 0
    private var nonWindowStrikes = 0

    private var dragWindow: WindowDescriptor?
    private var initialFrame: CGRect = .zero
    private var pointerOrigin: CGPoint = .zero
    private var unsnapAttempted = false

    private var pendingAction: SnapAction?
    private var pendingDisplayID: CGDirectDisplayID?

    private var islandDisplayID: CGDirectDisplayID?
    private var lastDragLocation: CGPoint = .zero

    private struct VacantCacheKey: Hashable {
        let displayID: CGDirectDisplayID
        let targetWindowID: WindowID?
        let displayGeneration: UInt64
    }

    private var vacantCache: [VacantCacheKey: (slots: [VacantSlot], at: TimeInterval)] = [:]
    private var vacantFetchInFlight: Set<VacantCacheKey> = []

    private var intentHandlerID: UUID?
    private var motionHandlerID: UUID?

    private init() {
        start()
    }

    /// Idempotently (re)register with `EventHub`. Touching `.shared` also activates it.
    public func start() {
        guard intentHandlerID == nil else { return }
        intentHandlerID = EventHub.shared.addIntentHandler { [weak self] intent in
            self?.handleIntent(intent)
        }
        motionHandlerID = EventHub.shared.addMotionHandler { [weak self] motion in
            self?.handleMotion(motion)
        }
    }

    public func stop() {
        if let id = intentHandlerID { EventHub.shared.removeHandler(id) }
        if let id = motionHandlerID { EventHub.shared.removeHandler(id) }
        intentHandlerID = nil
        motionHandlerID = nil
        resetDrag()
    }

    // MARK: - EventHub entry points

    public func handleIntent(_ intent: TapIntent) {
        switch intent {
        case .mouseDown(let location, let modifiers, _, _):
            handleMouseDown(location: location, modifiers: modifiers)
        case .mouseUp(let location, _, _, _):
            handleMouseUp(at: location)
        case .aeroShakeTriggered(_, _):
            if phase == .confirmed,
               let window = dragWindow,
               SettingsStore.shared.config.aeroShakeEnabled {
                WindowEngine.shared.toggleAeroShake(keeping: window.owner)
            }
        case .tapDisabledReset(_):
            resetDrag()
        default:
            break
        }
    }

    public func handleMotion(_ motion: CoalescedMotion) {
        switch phase {
        case .tracking:
            guard motion.isDragging else { return }
            probeDrag(motion: motion)
        case .confirmed:
            updateSnapPreview(at: motion.location)
        default:
            break
        }
    }

    // MARK: - Drag lifecycle

    private func handleMouseDown(location: CGPoint, modifiers: InputModifiers) {
        resetDrag()
        // ⌘-drag is the system window-move gesture; never snap it.
        guard !modifiers.contains(.command) else { return }

        phase = .capturing
        captureSeq &+= 1
        let seq = captureSeq
        let point = location
        let snap = DisplayCache.shared.snapshot

        Task { [weak self] in
            let window = await AXExecutor.shared.run {
                WindowIndex.shared.windowAt(point: point, displays: snap)
            }
            guard let self, seq == self.captureSeq, self.phase == .capturing else { return }
            guard let window,
                  window.frame != nil,
                  !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID),
                  !(SettingsStore.shared.config.excludeFullscreen && window.state.isFullscreen)
            else {
                self.phase = .idle
                return
            }
            self.dragWindow = window
            self.initialFrame = window.frame ?? .zero
            self.pointerOrigin = point
            self.phase = .tracking
        }
    }

    private func probeDrag(motion: CoalescedMotion) {
        guard let window = dragWindow else { return }
        let initial = initialFrame
        let now = motion.timestamp
        guard now - lastProbeAt >= Self.probeInterval, !probeInFlight else { return }
        lastProbeAt = now

        let pointerDelta = CGVector(
            dx: motion.location.x - pointerOrigin.x,
            dy: motion.location.y - pointerOrigin.y
        )

        // No CGWindowID → cannot discriminate move vs resize; fall back to pointer travel.
        guard let cgID = window.cgID else {
            if hypot(pointerDelta.dx, pointerDelta.dy) > 24 {
                confirmMove(pointer: motion.location)
            }
            return
        }

        probeSeq &+= 1
        let seq = probeSeq
        probeInFlight = true
        let origin = pointerOrigin

        Task { [weak self] in
            let current = await AXExecutor.shared.run {
                WindowIndex.shared.frameForCGWindow(cgID)
            }
            guard let self else { return }
            self.probeInFlight = false
            guard seq == self.probeSeq,
                  self.phase == .tracking,
                  let currentFrame = current else { return }

            let delta = CGVector(
                dx: motion.location.x - origin.x,
                dy: motion.location.y - origin.y
            )
            switch DragClassifier.classify(
                initialFrame: initial,
                currentFrame: currentFrame,
                pointerDelta: delta
            ) {
            case .undetermined:
                break
            case .windowMove:
                self.confirmMove(pointer: motion.location)
            case .windowResize:
                self.resetDrag()
            case .nonWindow:
                // Require consecutive verdicts so a single lagging frame can't kill the drag.
                self.nonWindowStrikes += 1
                if self.nonWindowStrikes >= Self.nonWindowStrikesRequired {
                    self.resetDrag()
                }
            }
        }
    }

    private func confirmMove(pointer: CGPoint) {
        phase = .confirmed
        guard let window = dragWindow else { return }
        if !unsnapAttempted {
            unsnapAttempted = true
            Task { _ = await WindowEngine.shared.tryUnsnapOnDrag(window: window, pointerQuartz: pointer) }
        }
        if let display = DisplayCache.shared.snapshot.display(containing: pointer) {
            requestVacantSlots(on: display, excluding: window.id)
        }
        updateSnapPreview(at: pointer)
    }

    private func handleMouseUp(at releasePoint: CGPoint) {
        let window = dragWindow
        var action: SnapAction?
        var displayID: CGDirectDisplayID?
        if phase == .confirmed, let window {
            (action, displayID) = releaseAction(at: releasePoint, window: window)
        }
        resetDrag()
        guard let action, let window else { return }
        Task {
            _ = await WindowEngine.shared.execute(
                action: action,
                on: window,
                preferredDisplayID: displayID
            )
        }
    }

    /// Resolve the snap target from the actual mouse-up location instead of the last motion sample.
    private func releaseAction(
        at point: CGPoint,
        window: WindowDescriptor
    ) -> (SnapAction?, CGDirectDisplayID?) {
        guard let display = DisplayCache.shared.snapshot.display(containing: point) else {
            return (nil, nil)
        }

        if let islandDisplay = islandInteractionDisplay(at: point, pointerDisplay: display) {
            islandDisplayID = islandDisplay.id
            ensureIslandVisible(on: islandDisplay, excluding: window.id)
            SnapIslandController.shared.updatePointer(quartzPoint: point, targetWindow: window)
            let action = SnapIslandController.shared.selectedAction
            return (action, action == nil ? nil : islandDisplay.id)
        }

        guard SettingsStore.shared.config.edgeSnapEnabled else { return (nil, nil) }
        let action = edgeSnapAction(at: point, on: display, excluding: window.id)
        return (action, action == nil ? nil : display.id)
    }

    private func resetDrag() {
        phase = .idle
        captureSeq &+= 1
        probeSeq &+= 1
        probeInFlight = false
        lastProbeAt = 0
        nonWindowStrikes = 0
        dragWindow = nil
        initialFrame = .zero
        pointerOrigin = .zero
        unsnapAttempted = false
        pendingAction = nil
        pendingDisplayID = nil
        islandDisplayID = nil
        SnapIslandController.shared.hide()
        FootprintOverlay.shared.hide()
    }

    // MARK: - Snap Island + Edge Snap preview

    private func updateSnapPreview(at point: CGPoint) {
        lastDragLocation = point
        guard let window = dragWindow,
              let display = DisplayCache.shared.snapshot.display(containing: point)
        else {
            SnapIslandController.shared.hide()
            islandDisplayID = nil
            pendingAction = nil
            pendingDisplayID = nil
            FootprintOverlay.shared.hide()
            return
        }

        let cfg = SettingsStore.shared.config

        if let islandDisplay = islandInteractionDisplay(at: point, pointerDisplay: display) {
            islandDisplayID = islandDisplay.id
            ensureIslandVisible(on: islandDisplay, excluding: window.id)
            SnapIslandController.shared.updatePointer(quartzPoint: point, targetWindow: window)
            pendingAction = SnapIslandController.shared.selectedAction
            pendingDisplayID = islandDisplay.id
            return
        }

        SnapIslandController.shared.hide()
        islandDisplayID = nil

        guard cfg.edgeSnapEnabled else {
            pendingAction = nil
            pendingDisplayID = nil
            FootprintOverlay.shared.hide()
            return
        }

        pendingAction = edgeSnapAction(at: point, on: display, excluding: window.id)
        pendingDisplayID = pendingAction == nil ? nil : display.id

        guard let action = pendingAction,
              let plan = WindowEngine.shared.previewPlan(
                  action: action,
                  target: window,
                  preferredDisplayID: display.id
              ),
              let placement = plan.primaryPlacement else {
            FootprintOverlay.shared.hide()
            return
        }
        FootprintOverlay.shared.show(quartzFrame: placement.targetFrame, animated: true)
    }

    /// Snap Island stays engaged while the pointer is in the top activation band or inside
    /// the visible island panel plus a 24pt approach corridor.
    private func islandInteractionDisplay(
        at point: CGPoint,
        pointerDisplay: DisplayInfo
    ) -> DisplayInfo? {
        guard SettingsStore.shared.config.snapIslandEnabled else { return nil }
        if isInIslandActivationBand(at: point, on: pointerDisplay) {
            return pointerDisplay
        }
        guard let panelFrame = SnapIslandController.shared.panelFrameQuartz,
              panelFrame.insetBy(dx: -24, dy: -24).contains(point) else {
            return nil
        }
        if let islandDisplayID,
           let display = DisplayCache.shared.snapshot.display(withID: islandDisplayID) {
            return display
        }
        return pointerDisplay
    }

    private func isInIslandActivationBand(at point: CGPoint, on display: DisplayInfo) -> Bool {
        let threshold = CGFloat(SettingsStore.shared.config.edgeTriggerThreshold)
        let islandZoneHeight = max(48, threshold * 2)
        return point.y >= display.bounds.minY
            && point.y - display.bounds.minY <= islandZoneHeight
            && abs(point.x - display.bounds.midX) <= display.bounds.width * 0.225
    }

    /// Corners take precedence over edges; vacant-slot snap wins when the pointer
    /// is near an unoccupied half/slot on this display.
    private func edgeSnapAction(
        at point: CGPoint,
        on display: DisplayInfo,
        excluding targetID: WindowID
    ) -> SnapAction? {
        let b = display.bounds
        let t = CGFloat(SettingsStore.shared.config.edgeTriggerThreshold)
        let inLeft = point.x - b.minX <= t
        let inRight = b.maxX - point.x <= t
        let inTop = point.y - b.minY <= t
        let inBottom = b.maxY - point.y <= t

        var action: SnapAction?
        if inTop && inLeft {
            action = .layout(.topLeftQuarter, allowCycle: false)
        } else if inTop && inRight {
            action = .layout(.topRightQuarter, allowCycle: false)
        } else if inBottom && inLeft {
            action = .layout(.bottomLeftQuarter, allowCycle: false)
        } else if inBottom && inRight {
            action = .layout(.bottomRightQuarter, allowCycle: false)
        } else if inLeft {
            action = .layout(.leftHalf, allowCycle: false)
        } else if inRight {
            action = .layout(.rightHalf, allowCycle: false)
        } else if inTop {
            action = .layout(.maximize, allowCycle: false)
        } else if inBottom {
            action = .layout(.bottomHalf, allowCycle: false)
        }

        let nearDisplayEdge = inLeft || inRight || inTop || inBottom
        if nearDisplayEdge,
           let slot = vacantSlot(near: point, on: display, threshold: t, excluding: targetID) {
            action = .fillVacant(slot)
        }
        return action
    }

    // MARK: - Vacant slots (cached, off-tap fetch)

    private func vacantCacheKey(
        for displayID: CGDirectDisplayID,
        targetWindowID: WindowID?
    ) -> VacantCacheKey {
        VacantCacheKey(
            displayID: displayID,
            targetWindowID: targetWindowID,
            displayGeneration: DisplayCache.shared.snapshot.generation
        )
    }

    private func cachedVacantSlots(
        for displayID: CGDirectDisplayID,
        targetWindowID: WindowID?
    ) -> [VacantSlot]? {
        let key = vacantCacheKey(for: displayID, targetWindowID: targetWindowID)
        guard let entry = vacantCache[key],
              ProcessInfo.processInfo.systemUptime - entry.at <= Self.vacantTTL else {
            return nil
        }
        return entry.slots
    }

    private func ensureIslandVisible(on display: DisplayInfo, excluding targetID: WindowID) {
        if SnapIslandController.shared.isVisible, islandDisplayID == display.id { return }
        islandDisplayID = display.id
        SnapIslandController.shared.show(
            on: display,
            vacantSlots: cachedVacantSlots(for: display.id, targetWindowID: targetID) ?? []
        )
        requestVacantSlots(on: display, excluding: targetID)
    }

    private func requestVacantSlots(on display: DisplayInfo, excluding targetID: WindowID?) {
        let key = vacantCacheKey(for: display.id, targetWindowID: targetID)
        guard !vacantFetchInFlight.contains(key) else { return }
        vacantFetchInFlight.insert(key)
        Task { [weak self] in
            let slots = await WindowEngine.shared.vacantSlots(on: display, excluding: targetID)
            guard let self else { return }
            self.vacantFetchInFlight.remove(key)
            guard targetID == nil || self.dragWindow?.id == targetID,
                  DisplayCache.shared.snapshot.generation == key.displayGeneration else { return }
            self.vacantCache[key] = (slots, ProcessInfo.processInfo.systemUptime)
            // Refresh an already-visible island / re-evaluate the current pointer position.
            if self.islandDisplayID == display.id,
               self.phase == .confirmed,
               SnapIslandController.shared.isVisible {
                SnapIslandController.shared.show(on: display, vacantSlots: slots)
                if let window = self.dragWindow {
                    SnapIslandController.shared.updatePointer(
                        quartzPoint: self.lastDragLocation,
                        targetWindow: window
                    )
                }
            }
        }
    }

    /// Nearest vacant slot whose frame (expanded by `threshold`) contains `point`.
    /// Half-size slots are preferred over quarters/thirds.
    private func vacantSlot(
        near point: CGPoint,
        on display: DisplayInfo,
        threshold: CGFloat,
        excluding targetID: WindowID
    ) -> VacantSlot? {
        guard let slots = cachedVacantSlots(for: display.id, targetWindowID: targetID) else {
            requestVacantSlots(on: display, excluding: targetID)
            return nil
        }
        var best: VacantSlot?
        var bestIsHalf = false
        var bestArea: CGFloat = -1
        for slot in slots where slot.displayID == display.id {
            let expanded = slot.resolvedFrame.insetBy(dx: -threshold, dy: -threshold)
            guard expanded.contains(point) else { continue }
            let n = slot.normalized
            let isHalf = (abs(n.w - 0.5) < 0.01 && abs(n.h - 1.0) < 0.01)
                || (abs(n.w - 1.0) < 0.01 && abs(n.h - 0.5) < 0.01)
            let area = slot.resolvedFrame.width * slot.resolvedFrame.height
            let better = (isHalf && !bestIsHalf) || (isHalf == bestIsHalf && area > bestArea)
            if better {
                best = slot
                bestIsHalf = isHalf
                bestArea = area
            }
        }
        return best
    }
}

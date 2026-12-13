import Cocoa
import VeloCore

/// Drives the pure `TrackFlowFSM` from tap-thread intents + global magnify events,
/// owns titlebar eligibility polling, and executes every committed `TrackFlowSelection`.
@MainActor
public final class TrackFlowCoordinator {
    public static let shared = TrackFlowCoordinator()

    /// Whether the pointer is currently over an eligible window titlebar (published to `TapPolicy`).
    public private(set) var isTitlebarEligible = false
    /// Exact Quartz titlebar rect for the currently eligible window (`.zero` when ineligible).
    public private(set) var eligibleTitlebarRect: CGRect = .zero
    public var onTitlebarEligibilityChanged: ((Bool) -> Void)?

    private var fsm = TrackFlowFSM()
    private var isRunning = false

    private var intentToken: UUID?
    private var motionToken: UUID?
    private var magnifyMonitor: Any?
    private var sessionTimer: Timer?

    // Off-tap titlebar eligibility (throttled ~15Hz on idle motion).
    private var eligibilityInFlight = false
    private var lastEligibilityCheck: TimeInterval = 0
    private let eligibilityInterval: TimeInterval = 1.0 / 15.0
    private var eligibleWindow: WindowDescriptor?
    private var cachedVacantSlots: [VacantSlot] = []

    // Active session state.
    private var gestureWindow: WindowDescriptor?
    private var escapeEpoch: UInt64 = 0
    private var gestureGeneration: UInt64 = 0
    private var sessionAnchor: CGPoint = .zero

    private init() {}

    // MARK: - Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        intentToken = EventHub.shared.addIntentHandler { [weak self] intent in
            self?.handleIntent(intent)
        }
        motionToken = EventHub.shared.addMotionHandler { [weak self] motion in
            self?.handleMotion(motion)
        }
        magnifyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .magnify) { [weak self] event in
            MainActor.assumeIsolated { self?.handleMagnify(event) }
        }
    }

    public func stop() {
        isRunning = false
        if let intentToken { EventHub.shared.removeHandler(intentToken) }
        if let motionToken { EventHub.shared.removeHandler(motionToken) }
        intentToken = nil
        motionToken = nil
        if let magnifyMonitor { NSEvent.removeMonitor(magnifyMonitor) }
        magnifyMonitor = nil
        eligibilityInFlight = false
        sessionTimer?.invalidate()
        sessionTimer = nil
        gestureGeneration &+= 1
        apply(fsm.cancelSession())
        TrackFlowHUD.shared.hide()
        clearTitlebarEligibility()
        gestureWindow = nil
        cachedVacantSlots = []
    }

    // MARK: - Event entry points

    public func handleIntent(_ intent: TapIntent) {
        guard isRunning else { return }
        switch intent {
        case .trackFlowBegin(let location, let phaseLessWheel, let timestamp, _):
            sessionAnchor = location
            startSession(phaseLessWheel: phaseLessWheel, now: timestamp)
        case .trackFlowScroll(let dx, let dy, let timestamp, _):
            apply(fsm.handleScroll(dx: dx, dy: dy, now: timestamp))
        case .trackFlowEnd:
            apply(fsm.endSession())
        case .trackFlowCancel:
            apply(fsm.cancelSession())
        case .tapDisabledReset:
            apply(fsm.cancelSession())
        case .maximizeUndoRequested(let undoID, let timestamp, _):
            Task { _ = await WindowEngine.shared.tryMaximizeUndo(now: timestamp, undoID: undoID) }
        default:
            break
        }
    }

    public func handleMotion(_ motion: CoalescedMotion) {
        guard isRunning, SettingsStore.shared.config.trackFlowEnabled else { return }
        // Never steal eligibility polling while a gesture session owns the pointer.
        guard !isSessionActive, !motion.isDragging else { return }
        refreshEligibility(at: motion.location)
    }

    // MARK: - Titlebar eligibility (~15Hz, off-tap AX)

    private func refreshEligibility(at point: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastEligibilityCheck >= eligibilityInterval, !eligibilityInFlight else { return }
        lastEligibilityCheck = now
        eligibilityInFlight = true

        let snap = DisplayCache.shared.snapshot
        let excludedBundleIDs = SettingsStore.shared.excludedBundleIDSet(for: .trackFlow)
        let excludeFullscreen = SettingsStore.shared.config.excludeFullscreen
        Task { @MainActor in
            defer { self.eligibilityInFlight = false }
            let hit = await AXExecutor.shared.run {
                AXExecutor.shared.titlebarWindowAt(
                    point: point,
                    displays: snap,
                    excludedBundleIDs: excludedBundleIDs,
                    excludeFullscreen: excludeFullscreen
                )
            }
            guard self.isRunning, !Task.isCancelled, !self.isSessionActive else { return }

            if let hit {
                let window = hit.window
                let titlebarRect = hit.titlebarRect
                var slots: [VacantSlot] = []
                if let display = snap.display(withID: window.displayID ?? 0)
                    ?? snap.display(containing: point)
                    ?? snap.primary {
                    slots = await WindowEngine.shared.vacantSlots(on: display, excluding: window.id)
                }
                guard self.isRunning, !Task.isCancelled, !self.isSessionActive else { return }

                guard !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID, in: .trackFlow) else {
                    self.clearTitlebarEligibility()
                    return
                }
                let shouldNotify = !self.isTitlebarEligible
                    || self.eligibleTitlebarRect != titlebarRect
                    || self.eligibleWindow?.id != window.id
                self.eligibleWindow = window
                self.eligibleTitlebarRect = titlebarRect
                self.cachedVacantSlots = slots
                self.isTitlebarEligible = true
                if shouldNotify {
                    self.onTitlebarEligibilityChanged?(true)
                }
            } else {
                self.clearTitlebarEligibility()
            }
        }
    }

    public func invalidateExcludedTarget() {
        if SettingsStore.shared.isExcluded(bundleID: eligibleWindow?.owner.bundleID, in: .trackFlow) {
            clearTitlebarEligibility()
        }
    }

    private func clearTitlebarEligibility() {
        eligibleWindow = nil
        eligibleTitlebarRect = .zero
        cachedVacantSlots = []
        isTitlebarEligible = false
        onTitlebarEligibilityChanged?(false)
    }

    // MARK: - Session lifecycle

    private(set) var isSessionActive = false
    private var fsmActive: Bool {
        switch fsm.phase {
        case .active: return true
        default: return false
        }
    }

    private func startSession(phaseLessWheel: Bool, now: TimeInterval) {
        guard !isSessionActive else { return }
        gestureGeneration &+= 1
        gestureWindow = eligibleWindow
        apply(fsm.beginSession(
            now: now,
            hasVacantSlots: !cachedVacantSlots.isEmpty,
            phaseLessWheel: phaseLessWheel
        ))
        refreshSessionContext(at: sessionAnchor, generation: gestureGeneration)
    }

    /// Best-effort async vacant-slot refresh for the frozen gesture target window.
    private func refreshSessionContext(at location: CGPoint, generation: UInt64) {
        guard let target = gestureWindow ?? eligibleWindow else { return }
        let snap = DisplayCache.shared.snapshot
        guard let display = snap.display(withID: target.displayID ?? 0)
            ?? snap.display(containing: location)
            ?? snap.primary else { return }
        Task { @MainActor in
            guard generation == self.gestureGeneration,
                  self.isSessionActive,
                  !Task.isCancelled else { return }
            let slots = await WindowEngine.shared.vacantSlots(on: display, excluding: target.id)
            guard generation == self.gestureGeneration,
                  self.isSessionActive,
                  !Task.isCancelled else { return }
            self.cachedVacantSlots = slots
        }
    }

    private func syncSessionTimer() {
        if isSessionActive {
            guard sessionTimer == nil else { return }
            sessionTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.apply(self.fsm.tick(now: ProcessInfo.processInfo.systemUptime))
                }
            }
        } else {
            sessionTimer?.invalidate()
            sessionTimer = nil
        }
    }

    // MARK: - Effects → HUD / engine

    private func apply(_ effects: [TrackFlowEffect]) {
        if isSessionActive != fsmActive {
            isSessionActive = fsmActive
            if isSessionActive { escapeEpoch = EventHub.shared.trackFlowEscapeEpoch }
            AppCoordinator.shared.publishTapPolicy()
        }
        for effect in effects {
            switch effect {
            case .showHUD(let tier, let selection):
                TrackFlowHUD.shared.show(
                    at: sessionAnchor,
                    tier: tier,
                    selection: selection,
                    previewQuartzFrame: previewFrame(for: selection)
                )
            case .updateHUD(let tier, let selection, let haptic):
                if haptic { WindowEngine.shared.performHaptic(.generic) }
                TrackFlowHUD.shared.update(
                    tier: tier,
                    selection: selection,
                    previewQuartzFrame: previewFrame(for: selection)
                )
            case .hideHUD:
                TrackFlowHUD.shared.hide()
            case .commit(let selection):
                commit(selection)
            }
        }
        if !isSessionActive {
            gestureWindow = nil
        }
        syncSessionTimer()
    }

    /// Live target-frame outline for geometric selections (nil for commands / destructive stages).
    private func previewFrame(for selection: TrackFlowSelection) -> CGRect? {
        guard let target = gestureWindow ?? eligibleWindow else { return nil }
        let engine = WindowEngine.shared
        switch selection {
        case .layout(let id):
            return engine.previewPlan(
                action: .layout(id, allowCycle: SettingsStore.shared.config.subsequentCycleEnabled),
                target: target
            )?.primaryPlacement?.targetFrame
        case .vacantSlot(let index):
            guard cachedVacantSlots.indices.contains(index) else { return nil }
            return engine.previewPlan(
                action: .fillVacant(cachedVacantSlots[index]),
                target: target
            )?.primaryPlacement?.targetFrame
        case .nextDisplay:
            return engine.previewPlan(action: .moveDisplayOffset(1), target: target)?.primaryPlacement?.targetFrame
        case .previousDisplay:
            return engine.previewPlan(action: .moveDisplayOffset(-1), target: target)?.primaryPlacement?.targetFrame
        default:
            return nil
        }
    }

    // MARK: - Commit execution

    private func commit(_ selection: TrackFlowSelection) {
        guard selection != .none else { return }
        let capturedTarget = gestureWindow ?? eligibleWindow
        let capturedSlots = cachedVacantSlots
        let initialEscapeEpoch = escapeEpoch
        Task { @MainActor in
            let engine = WindowEngine.shared
            var target = capturedTarget
            if target == nil { target = await self.resolveFocusedWindow() }
            guard initialEscapeEpoch == EventHub.shared.trackFlowEscapeEpoch,
                  !SettingsStore.shared.isExcluded(bundleID: target?.owner.bundleID, in: .trackFlow) else { return }
            let cycle = SettingsStore.shared.config.subsequentCycleEnabled
            switch selection {
            case .none:
                break
            case .layout(let id):
                _ = await engine.execute(action: .layout(id, allowCycle: cycle), on: target, scope: .trackFlow)
            case .vacantSlot(let index):
                guard capturedSlots.indices.contains(index), let target else { return }
                _ = await engine.execute(action: .fillVacant(capturedSlots[index]), on: target, scope: .trackFlow)
            case .minimize:
                guard let id = target?.id else { return }
                _ = await engine.executeCommand(.minimize(id))
                engine.performHaptic()
            case .toggleFullscreen:
                guard let id = target?.id else { return }
                _ = await engine.executeCommand(.toggleNativeFullscreen(id))
                engine.performHaptic()
            case .nextDisplay:
                _ = await engine.execute(action: .moveDisplayOffset(1), on: target, scope: .trackFlow)
            case .previousDisplay:
                _ = await engine.execute(action: .moveDisplayOffset(-1), on: target, scope: .trackFlow)
            case .closeWindowStage:
                guard let id = target?.id else { return }
                engine.performHaptic(.levelChange)
                _ = await engine.executeCommand(.close(id))
            case .quitAppStage:
                guard let owner = target?.owner else { return }
                engine.performHaptic(.levelChange)
                _ = await engine.executeCommand(.quitApp(owner))
            }
        }
    }

    private func resolveFocusedWindow() async -> WindowDescriptor? {
        let snap = DisplayCache.shared.snapshot
        return await AXExecutor.shared.run {
            AXExecutor.shared.focusedWindow(displays: snap)
        }
    }

    // MARK: - Trackpad pinch/spread (global magnify monitor)

    private func handleMagnify(_ event: NSEvent) {
        guard isRunning, SettingsStore.shared.config.trackFlowEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        switch event.phase {
        case .began:
            // Pinch on an eligible titlebar starts a TrackFlow session directly.
            guard isTitlebarEligible, !isSessionActive,
                  eligibleTitlebarRect.contains(quartzLocation(of: event)),
                  SettingsStore.shared.config.trackFlowRequiresOption != true || event.modifierFlags.contains(.option)
            else { return }
            sessionAnchor = quartzLocation(of: event)
            gestureGeneration &+= 1
            gestureWindow = eligibleWindow
            apply(fsm.beginSession(
                now: now,
                hasVacantSlots: !cachedVacantSlots.isEmpty,
                phaseLessWheel: false
            ))
            apply(fsm.handleMagnify(delta: event.magnification, now: now))
        case .changed:
            apply(fsm.handleMagnify(delta: event.magnification, now: now))
        case .ended:
            apply(fsm.endSession())
        case .cancelled:
            apply(fsm.cancelSession())
        default:
            break
        }
    }

    /// `NSEvent.cgEvent.location` is already Quartz top-left; `mouseLocation` is AppKit (bottom-left origin).
    private func quartzLocation(of event: NSEvent) -> CGPoint {
        if let location = event.cgEvent?.location { return location }
        let flipY = DisplayCache.shared.snapshot.appKitFlipY
        return ScreenGeometry.appKitToQuartz(NSEvent.mouseLocation, appKitFlipY: flipY)
    }
}

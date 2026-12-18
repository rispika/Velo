import Cocoa
import ServiceManagement
import VeloCore

/// Top-level orchestrator wiring `VeloCore`, shared adapters, all 5 feature suites, and native UI.
@MainActor
public final class AppCoordinator: NSObject, NSApplicationDelegate {
    public static let shared = AppCoordinator()

    private var frontBundleID: String?
    private var policyGeneration: UInt64 = 0
    private var permissionTimer: Timer?
    private var intentHandlerID: UUID?
    private var motionHandlerID: UUID?

    // Dynamic policy inputs published into EventHub's lock-free TripleBuffer
    private var isMissionControlActive = false
    private var missionControlCloseButtonRect = CGRect.zero
    private var missionControlCloseButtonToken: UInt64 = 0
    private var trackFlowTitlebarRect: CGRect = .zero
    private var dockPreviewPanelRect: CGRect = .zero
    private var splitDividerHotRect: CGRect = .zero
    private var isRecordingShortcut = false
    private var isFullscreenActive = false
    private var cmdTabWindowCount = 0
    private var cmdTabWindowCountEpoch: UInt64 = 0

    private override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        _ = DisplayCache.shared.refresh()

        // 1. Global Carbon HotKeys
        HotKeyCenter.shared.onAction = { action in
            WindowEngine.shared.executeShortcut(action)
        }
        _ = HotKeyCenter.shared.reload()

        // 2. Wire Settings -> DockLock prerequisite HUD
        SettingsWindowController.shared.onRequestDockLockEnable = { displayUUID in
            let ok = DockLockController.shared.attemptEnable(displayUUID: displayUUID)
            if ok { self.publishTapPolicy() }
            return ok
        }

        // 3. Wire dynamic policy publishers
        WindowEngine.shared.onMaximizeUndoAvailabilityChanged = { [weak self] in
            self?.publishTapPolicy()
        }
        TrackFlowCoordinator.shared.onTitlebarEligibilityChanged = { [weak self] _ in
            guard let self else { return }
            self.setTrackFlowTitlebarRect(TrackFlowCoordinator.shared.eligibleTitlebarRect)
        }
        MissionControlProController.shared.onMissionControlStateChanged = { [weak self] active in
            guard let self else { return }
            self.isMissionControlActive = active
            self.publishTapPolicy()
        }

        // 4. Start self-registering & lifecycle modules
        _ = WorkspaceController.shared
        DragSnapCoordinator.shared.start()
        TrackFlowCoordinator.shared.start()
        CommandTabPlusController.shared.start()
        MissionControlProController.shared.start()
        FlickDockController.shared.start()

        // 5. Route shared EventHub intents & coalesced motion to remaining modules
        intentHandlerID = EventHub.shared.addIntentHandler { intent in
            QuickRing.shared.handle(intent)
            PowerController.shared.handle(intent)
            CommandTabPlusController.shared.handleIntent(intent)
            MissionControlProController.shared.handleIntent(intent)
            DockPreviewController.shared.handleIntent(intent)
            SplitDividerController.shared.handleIntent(intent)
            FlickDockController.shared.handleIntent(intent)
        }
        motionHandlerID = EventHub.shared.addMotionHandler { motion in
            if let start = motion.modifierStart {
                PowerController.shared.drag(to: motion.location, start: start)
                return
            }
            QuickRing.shared.move(motion.location)
            MissionControlProController.shared.handleMotion(motion)
            DockPreviewController.shared.handleMotion(motion)
            SplitDividerController.shared.handleMotion(motion)
        }

        // 6. Native MenuBar & Onboarding
        MenuBarController.shared.setup()
        SafeModeController.shared.configure()
        MenuBarController.shared.setVisible(SettingsStore.shared.config.showMenuBarIcon)
        OnboardingWindowController.shared.showIfNeeded()

        // 7. React to settings, display topology, space & frontmost-app fullscreen changes
        let nc = NotificationCenter.default
        let wnc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: SettingsStore.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                SafeModeController.shared.configure()
                if !SettingsStore.shared.config.power.stash { PowerController.shared.recoverStashes() }
                if !SettingsStore.shared.config.power.snapGroups { SnapGroupController.shared.disable() }
                _ = HotKeyCenter.shared.reload()
                MenuBarController.shared.setVisible(SettingsStore.shared.config.showMenuBarIcon)
                TrackFlowCoordinator.shared.invalidateExcludedTarget()
                self?.syncLaunchAtLogin()
                self?.publishTapPolicy()
            }
        }
        nc.addObserver(forName: DisplayCache.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshFullscreenSuspension()
                self?.publishTapPolicy()
            }
        }
        wnc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshFullscreenSuspension()
                await SnapGroupController.shared.spaceChanged()
            }
        }
        wnc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                self?.refreshFullscreenSuspension()
                self?.publishTapPolicy()
            }
        }

        _ = PowerController.shared // Capture the initial display signature before any change.
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in PowerController.shared.screenChanged() }
        }
        wnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in PowerController.shared.screenChanged(fromWake: true) }
        }
        frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        refreshFullscreenSuspension()
        publishTapPolicy()
        startEventHubOrWatchPermission()
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            Task { @MainActor in
                guard let route = VeloRoute(url) else {
                    NSLog("Velo: invalid URL route")
                    NSSound.beep()
                    return
                }
                if !(await PowerController.shared.run(route)) {
                    NSLog("Velo: disabled route or no matching target (%@)", url.host ?? "unknown")
                    NSSound.beep()
                }
            }
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        PowerController.shared.restoreAll()
        permissionTimer?.invalidate()
        if let id = intentHandlerID { EventHub.shared.removeHandler(id) }
        if let id = motionHandlerID { EventHub.shared.removeHandler(id) }
        DragSnapCoordinator.shared.stop()
        TrackFlowCoordinator.shared.stop()
        CommandTabPlusController.shared.stop()
        MissionControlProController.shared.stop()
        FlickDockController.shared.stop()
        DockPreviewController.shared.hide()
        SplitDividerController.shared.hide()
        EventHub.shared.stop()
        HotKeyCenter.shared.unregisterAll()
    }

    // MARK: - Policy Mutators for Feature Modules

    public func setTrackFlowTitlebarRect(_ rect: CGRect) {
        guard trackFlowTitlebarRect != rect else { return }
        trackFlowTitlebarRect = rect
        publishTapPolicy()
    }

    public func setDockPreviewPanelRect(_ rect: CGRect) {
        guard dockPreviewPanelRect != rect else { return }
        dockPreviewPanelRect = rect
        publishTapPolicy()
    }

    public func setSplitDividerHotRect(_ rect: CGRect) {
        guard splitDividerHotRect != rect else { return }
        splitDividerHotRect = rect
        publishTapPolicy()
    }

    public func setMissionControlTarget(rect: CGRect, token: UInt64) {
        guard missionControlCloseButtonRect != rect || missionControlCloseButtonToken != token else { return }
        missionControlCloseButtonRect = rect
        missionControlCloseButtonToken = token
        publishTapPolicy()
    }

    public func setRecordingShortcut(_ recording: Bool) {
        guard isRecordingShortcut != recording else { return }
        isRecordingShortcut = recording
        HotKeyCenter.shared.setSuspended(recording)
        publishTapPolicy()
    }

    public func setCmdTabWindowCount(_ count: Int, navEpoch: UInt64) {
        let clamped = max(0, min(9, count))
        guard cmdTabWindowCount != clamped || cmdTabWindowCountEpoch != navEpoch else { return }
        cmdTabWindowCount = clamped
        cmdTabWindowCountEpoch = navEpoch
        publishTapPolicy()
    }

    public func publishTapPolicy() {
        let cfg = SettingsStore.shared.config
        let snap = DisplayCache.shared.snapshot
        let prereqs = DisplayCache.shared.readDockLockPrerequisites()
        let guards = DockLockPolicy.buildGuards(
            snapshot: snap,
            lockedDisplayUUID: cfg.dockLockDisplayUUID,
            enabled: cfg.dockLockEnabled,
            prerequisitesMet: prereqs.isSatisfied,
            suspendedForFullscreen: isFullscreenActive
        )
        let undo = WindowEngine.shared.activeMaximizeUndo

        policyGeneration &+= 1
        var policy = TapPolicy(
            generation: policyGeneration,
            isReady: AXIsProcessTrusted(),
            safeModeEnabled: SafeModeController.shared.enabled,
            isRecordingShortcut: isRecordingShortcut,
            displayShortcutsEnabled: cfg.displayShortcutsEnabled,
            edgeSnapEnabled: cfg.edgeSnapEnabled,
            snapIslandEnabled: cfg.snapIslandEnabled,
            aeroShakeEnabled: cfg.aeroShakeEnabled,
            trackFlowEnabled: cfg.trackFlowEnabled,
            trackFlowSessionActive: TrackFlowCoordinator.shared.isSessionActive,
            trackFlowRequiresOption: cfg.trackFlowRequiresOption == true,
            dockPreviewEnabled: cfg.dockPreviewEnabled,
            flickDockEnabled: cfg.flickDockEnabled,
            dockLockEnabled: cfg.dockLockEnabled && prereqs.isSatisfied && !isFullscreenActive,
            commandTabPlusEnabled: cfg.commandTabPlusEnabled
                && !(cfg.power.bypassVM && Switcher.passthrough(frontBundleID))
                && !SettingsStore.shared.isExcluded(
                bundleID: frontBundleID, in: .commandTab
            ),
            cmdTabWindowCount: cmdTabWindowCount,
            cmdTabWindowCountEpoch: cmdTabWindowCountEpoch,
            missionControlProEnabled: cfg.missionControlProEnabled,
            missionControlActive: isMissionControlActive,
            missionControlHasVerifiedTarget: !missionControlCloseButtonRect.isEmpty,
            missionControlCloseButtonRect: missionControlCloseButtonRect,
            missionControlCloseButtonToken: missionControlCloseButtonToken,
            trackFlowTitlebarRect: trackFlowTitlebarRect,
            dockPreviewPanelRect: dockPreviewPanelRect,
            splitDividerHotRect: cfg.splitDividerEnabled ? splitDividerHotRect : .zero,
            maximizeUndoID: undo?.id ?? 0,
            maximizeUndoCommittedAt: undo?.committedAt ?? 0,
            maximizeUndoDeadline: undo?.deadline ?? 0,
            dockRevealGuards: guards,
            dockHoverBounds: DisplayCache.shared.dockHoverZones()
        )
        if !cfg.shortcuts.values.contains(where: { $0.keyCode == cfg.power.ring.rawValue && $0.modifiers.isEmpty }) {
            policy.ringKey = cfg.power.ring
        }
        policy.switcherTrigger = cfg.power.optionTab ? .option : .command
        if cfg.power.dragEnabled && cfg.power.move != cfg.power.resize,
           cfg.power.background || (!isFullscreenActive &&
            !SettingsStore.shared.isExcluded(bundleID: frontBundleID, in: .snapping)) {
            policy.moveChord = cfg.power.move.modifiers
            policy.resizeChord = cfg.power.resize.modifiers
        }
        EventHub.shared.publishPolicy(policy)
    }

    public func startEventHubOrWatchPermission() {
        if AXIsProcessTrusted() {
            PowerController.shared.recoverStashes()
            EventHub.shared.start()
            publishTapPolicy()
            permissionTimer?.invalidate()
            permissionTimer = nil
        } else if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    if AXIsProcessTrusted() {
                        self?.startEventHubOrWatchPermission()
                    }
                }
            }
        }
    }

    private func refreshFullscreenSuspension() {
        let snap = DisplayCache.shared.snapshot
        Task { @MainActor [weak self] in
            let fs = await AXExecutor.shared.run {
                AXExecutor.shared.focusedWindow(displays: snap)?.state.isFullscreen ?? false
            }
            guard let self, self.isFullscreenActive != fs else { return }
            self.isFullscreenActive = fs
            self.publishTapPolicy()
        }
    }

    private func syncLaunchAtLogin() {
        let enabled = SettingsStore.shared.config.launchAtLogin
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            // Ignored in unsigned debug builds.
        }
    }
}

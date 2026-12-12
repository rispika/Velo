import ApplicationServices
import Cocoa
import QuartzCore
import VeloCore

@MainActor
public final class MissionControlProController {
    public static let shared = MissionControlProController()

    public private(set) var isMissionControlActive = false
    public var onMissionControlStateChanged: ((Bool) -> Void)?

    private var lastPoll: TimeInterval = 0
    private static let hoverResolveInterval: TimeInterval = 0.033

    private var pollTimer: Timer?
    private var settingsObserver: NSObjectProtocol?
    private var scene: MissionControlScene?
    private var sceneConfirmCount = 0
    private var sceneGeneration: UInt64 = 0
    private var pollInFlight = false
    private var isResolvingAction = false
    private var isClosingWindow = false

    private var closePanel: MissionClosePanel?
    private var closeButtonQuartzFrame = CGRect.zero
    private var hoveredTarget: MissionControlScene.Target?
    private var targetToken: UInt64 = 0
    private var lastMotionPoint = CGPoint.zero
    private var lastHoverResolve: TimeInterval = 0
    private var pendingHoverPoint: CGPoint?
    private var hoverTask: Task<Void, Never>?

    private init() {}

    // MARK: - Lifecycle and scene detection

    public func start() {
        guard settingsObserver == nil else { return }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.syncPolling() }
        }
        syncPolling()
    }

    public func stop() {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        stopPolling()
    }

    private func syncPolling() {
        guard SettingsStore.shared.config.missionControlProEnabled else {
            stopPolling()
            return
        }
        guard pollTimer == nil else { return }
        schedulePoll()
        poll()
    }

    private func schedulePoll() {
        pollTimer?.invalidate()
        let delay = MissionControlHitTesting.pollInterval(sceneDetected: sceneConfirmCount > 0)
        pollTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        pollTimer?.tolerance = delay * 0.1
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        sceneGeneration &+= 1
        leaveScene()
    }

    private func poll() {
        guard pollTimer != nil, !pollInFlight else { return }
        let displays = DisplayCache.shared.snapshot
        let generation = sceneGeneration
        lastPoll = ProcessInfo.processInfo.systemUptime
        pollInFlight = true
        Task { @MainActor in
            defer {
                self.pollInFlight = false
                if self.pollTimer != nil { self.schedulePoll() }
            }
            let next = await AXExecutor.shared.run {
                AXIsProcessTrusted() ? MissionControlScene.read(displays: displays) : nil
            }
            guard self.sceneGeneration == generation, SettingsStore.shared.config.missionControlProEnabled else { return }
            guard let next else {
                self.leaveScene()
                return
            }
            if !self.isMissionControlActive {
                self.sceneConfirmCount += 1
                guard self.sceneConfirmCount >= 2 else { return }
                self.isMissionControlActive = true
                self.lastMotionPoint = ScreenGeometry.appKitToQuartz(NSEvent.mouseLocation, appKitFlipY: displays.appKitFlipY)
                self.onMissionControlStateChanged?(true)
            }
            let previous = self.scene
            self.scene = next
            if previous != next {
                self.updateHover(at: self.lastMotionPoint)
            }
        }
    }

    private func leaveScene() {
        scene = nil
        sceneConfirmCount = 0
        resetHover()
        guard isMissionControlActive else { return }
        isMissionControlActive = false
        sceneGeneration &+= 1
        onMissionControlStateChanged?(false)
    }

    // MARK: - Hover and panel

    public func handleMotion(_ motion: CoalescedMotion) {
        guard isMissionControlActive else {
            // Wake promptly when pointer activity resumes, without polling AX for every move.
            if ProcessInfo.processInfo.systemUptime - lastPoll >= 0.5 { poll() }
            return
        }
        lastMotionPoint = motion.location
        let onCloseButton = MissionControlHitTesting.closeDiscContains(motion.location, in: closeButtonQuartzFrame)
        closePanel?.setPointerHovered(onCloseButton)
        if let hoveredTarget, !hoveredTarget.frame.contains(motion.location), !onCloseButton {
            clearTarget()
        }
        updateHover(at: motion.location)
    }

    /// Keep one resolution in flight and retain the latest pointer location while it runs.
    private func updateHover(at point: CGPoint) {
        guard isMissionControlActive else { return }
        pendingHoverPoint = point
        guard hoverTask == nil else { return }
        hoverTask = Task { @MainActor in
            let delay = Self.hoverResolveInterval - (ProcessInfo.processInfo.systemUptime - self.lastHoverResolve)
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.hoverTask = nil
                    if let point = self.pendingHoverPoint { self.updateHover(at: point) }
                }
            }
            let requestedPoint = self.pendingHoverPoint
            self.pendingHoverPoint = nil
            guard let point = requestedPoint, let scene = self.scene else { return }
            self.lastHoverResolve = ProcessInfo.processInfo.systemUptime
            let displays = DisplayCache.shared.snapshot
            let previousWindowID = self.hoveredTarget?.window.id
            let target = await AXExecutor.shared.run { () -> MissionControlScene.Target? in
                guard let target = scene.target(at: point, displays: displays),
                      target.window.id == previousWindowID || scene.hasLiveAccessibilityGroup() else { return nil }
                return target
            }
            guard !Task.isCancelled, self.scene == scene else { return }
            if let target, target.frame.contains(self.lastMotionPoint) {
                self.applyHover(target, displays: displays)
            } else if self.lastMotionPoint == point {
                self.clearTarget()
            }
        }
    }

    private func resetHover() {
        hoverTask?.cancel()
        hoverTask = nil
        pendingHoverPoint = nil
        clearTarget()
    }

    private func clearTarget() {
        guard hoveredTarget != nil else { return }
        hoveredTarget = nil
        closeButtonQuartzFrame = .zero
        targetToken &+= 1
        closePanel?.orderOut(nil)
        AppCoordinator.shared.setMissionControlTarget(rect: .zero, token: targetToken)
    }

    private func applyHover(_ target: MissionControlScene.Target, displays: DisplaySnapshot) {
        let thumbnail = target.frame
        guard let display = displays.display(for: thumbnail) else {
            clearTarget()
            return
        }
        if closePanel == nil { closePanel = MissionClosePanel() }
        guard let panel = closePanel else { return }

        // The close disc starts 6 pt inside the thumbnail. Keep the entire shadow margin on this display.
        let margin = MissionClosePanel.shadowMargin
        let side = MissionClosePanel.side
        let bounds = display.bounds
        let scale = display.backingScale
        let x = ((thumbnail.minX + 6 - margin) * scale).rounded() / scale
        let y = ((thumbnail.minY + 6 - margin) * scale).rounded() / scale
        let quartzFrame = CGRect(
            x: ScreenGeometry.clamp(x, min: bounds.minX, max: bounds.maxX - side),
            y: ScreenGeometry.clamp(y, min: bounds.minY, max: bounds.maxY - side),
            width: side,
            height: side
        )
        let panelFrame = ScreenGeometry.quartzToAppKit(quartzFrame, appKitFlipY: displays.appKitFlipY)
        let switchedWindow = target.window.id != hoveredTarget?.window.id
        if switchedWindow {
            panel.orderOut(nil)
            panel.resetInteractionState()
            targetToken &+= 1
        }
        if switchedWindow || panel.frame != panelFrame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(panelFrame, display: true, animate: false)
            CATransaction.commit()
        }
        if switchedWindow || !panel.isVisible { panel.orderFrontRegardless() }

        hoveredTarget = target
        closeButtonQuartzFrame = quartzFrame.insetBy(dx: margin, dy: margin)
        panel.setPointerHovered(MissionControlHitTesting.closeDiscContains(lastMotionPoint, in: closeButtonQuartzFrame))
        AppCoordinator.shared.setMissionControlTarget(rect: closeButtonQuartzFrame, token: targetToken)
    }

    // MARK: - Close and quit

    public func handleIntent(_ intent: TapIntent) {
        switch intent {
        case .missionControlCloseButton(let location, let token):
            guard token == targetToken, let window = hoveredTarget?.window,
                  MissionControlHitTesting.closeDiscContains(location, in: closeButtonQuartzFrame) else { return }
            closeAt(location: location, quitApp: false, expectedWindow: window.id)
        case .missionControlCloseShortcut(let location, let quitApp, _):
            closeAt(location: location, quitApp: quitApp)
        case .middleClick(let location, _, _):
            closeAt(location: location, quitApp: false)
        case .tapDisabledReset:
            sceneGeneration &+= 1
            resetHover()
        default:
            break
        }
    }

    /// Re-read the active scene and its target before every action, including clicks on the visible disc.
    private func closeAt(location: CGPoint, quitApp: Bool, expectedWindow: WindowID? = nil) {
        guard isMissionControlActive, !isResolvingAction, !isClosingWindow else { return }
        let displays = DisplayCache.shared.snapshot
        let generation = sceneGeneration
        isResolvingAction = true
        Task { @MainActor in
            defer { self.isResolvingAction = false }
            let result = await AXExecutor.shared.run { () -> (active: Bool, target: MissionControlScene.Target?) in
                guard let scene = MissionControlScene.read(displays: displays) else { return (false, nil) }
                return (true, scene.target(at: location, displays: displays))
            }
            guard self.sceneGeneration == generation, SettingsStore.shared.config.missionControlProEnabled else { return }
            guard result.active else {
                self.leaveScene()
                return
            }
            guard let window = result.target?.window, expectedWindow == nil || window.id == expectedWindow else { return }
            if quitApp {
                self.clearTarget()
                _ = await WindowEngine.shared.executeCommand(.quitApp(window.owner))
            } else {
                self.closeWindow(window)
            }
        }
    }

    private func closeWindow(_ window: WindowDescriptor) {
        isClosingWindow = true
        let id = window.id
        Task { @MainActor in
            defer { self.isClosingWindow = false }
            if self.hoveredTarget?.window.id == id { self.clearTarget() }
            let sent = await WindowEngine.shared.executeCommand(.close(id), allowReflow: true)
            if sent {
                // Give the app time to close or present a save sheet.
                for _ in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(150))
                    let state = await AXExecutor.shared.run {
                        AXExecutor.shared.checkWindowExistence(id)
                    }
                    if state == .missing { break }
                }
            }
            self.updateHover(at: self.lastMotionPoint)
        }
    }
}

@MainActor
private final class MissionClosePanel: NSPanel {
    static let shadowMargin: CGFloat = 8
    static let side: CGFloat = 24 + 2 * shadowMargin

    private let button = VeloCloseButton(style: .floatingGlass)

    init() {
        let frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        // Mission Control can route native mouse events directly to the Dock.
        // EventHub owns clicks inside the disc and leaves the shadow margin transparent to input.
        ignoresMouseEvents = true

        let container = NSView(frame: frame)
        container.wantsLayer = true
        container.layer?.masksToBounds = false
        button.frame = frame.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin)
        container.addSubview(button)
        contentView = container
    }

    func resetInteractionState() { button.resetInteractionState() }
    func setPointerHovered(_ hovered: Bool) { button.setPointerHovered(hovered) }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

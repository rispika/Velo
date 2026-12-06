import ApplicationServices
import Cocoa
import CoreGraphics
import VeloCore

/// Mission Control Pro: off-tap scene detection + hover-to-close `×` overlay.
/// Detects Mission Control / App Exposé via Dock-owned fullscreen backdrop windows
/// in `CGWindowListCopyWindowInfo` at ~4Hz, then tracks coalesced pointer motion to
/// offer one-click window close / app quit without leaving the scene.
@MainActor
public final class MissionControlProController {
    public static let shared = MissionControlProController()

    public private(set) var isMissionControlActive = false
    public var onMissionControlStateChanged: ((Bool) -> Void)?

    private static let pollInterval: TimeInterval = 0.25 // ~4Hz
    private static let hoverResolveInterval: TimeInterval = 0.066 // ~15Hz
    private static let dockThumbnailLimit = 80

    private var pollTimer: Timer?
    private var settingsObserver: NSObjectProtocol?
    private var closePanel: MissionClosePanel?
    private var closePanelQuartzFrame: CGRect?
    private var hoveredWindow: WindowDescriptor?
    private var lastMotionPoint = CGPoint.zero
    private var lastHoverResolve: TimeInterval = 0
    /// Invalidates every in-flight async hover/disambiguation when hover or scene changes.
    private var hoverGeneration: UInt64 = 0
    /// Consecutive positive scene detections required before entering Mission Control.
    private var sceneConfirmCount = 0
    private var sceneGeneration: UInt64 = 0
    private var pollInFlight = false
    private var isClosingWindow = false

    private init() {}

    // MARK: - Lifecycle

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
        if let obs = settingsObserver {
            NotificationCenter.default.removeObserver(obs)
            settingsObserver = nil
        }
        pollTimer?.invalidate()
        pollTimer = nil
        sceneConfirmCount = 0
        setActive(false)
        hoveredWindow = nil
        hideCloseButton()
        AppCoordinator.shared.setMissionControlVerifiedTarget(false)
    }

    /// The 4Hz detection timer runs ONLY while the feature is enabled.
    private func syncPolling() {
        guard SettingsStore.shared.config.missionControlProEnabled else {
            pollTimer?.invalidate()
            pollTimer = nil
            sceneConfirmCount = 0
            setActive(false)
            setHoveredWindow(nil)
            hideCloseButton()
            AppCoordinator.shared.setMissionControlVerifiedTarget(false)
            return
        }
        guard pollTimer == nil else { return }
        poll()
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    // MARK: - Intent & motion handling

    public func handleIntent(_ intent: TapIntent) {
        switch intent {
        case .missionControlCloseShortcut(let location, let quitApp, _):
            guard isMissionControlActive else { return }
            closeAt(location: location, quitApp: quitApp)
        case .middleClick(let location, _, _):
            guard isMissionControlActive else { return }
            closeAt(location: location, quitApp: false)
        case .tapDisabledReset:
            hoverGeneration &+= 1
            setHoveredWindow(nil)
            hideCloseButton()
        default:
            break
        }
    }

    public func handleMotion(_ motion: CoalescedMotion) {
        guard isMissionControlActive else { return }
        lastMotionPoint = motion.location
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastHoverResolve >= Self.hoverResolveInterval else { return }
        lastHoverResolve = now
        updateHover(at: motion.location)
    }

    // MARK: - Mission Control detection (~4Hz, off-tap safe)

    private func poll() {
        guard SettingsStore.shared.config.missionControlProEnabled, !pollInFlight else {
            if !SettingsStore.shared.config.missionControlProEnabled { setActive(false) }
            return
        }
        let displays = DisplayCache.shared.snapshot.displays
        pollInFlight = true
        Task { @MainActor in
            defer { self.pollInFlight = false }
            // CGWindowList scene detection runs OFF the MainActor.
            let detected = await AXExecutor.shared.run {
                Self.detectMissionControlBackdrop(displays: displays)
            }
            guard SettingsStore.shared.config.missionControlProEnabled else { return }
            if detected {
                // Debounce entry: require 2 consecutive positive checks.
                sceneConfirmCount += 1
                if sceneConfirmCount >= 2 { setActive(true) }
            } else {
                // Exit is immediate — no debounce on the way out.
                sceneConfirmCount = 0
                setActive(false)
            }
        }
    }

    /// True when `com.apple.dock` / `com.apple.WindowManager` own a layer 18–20
    /// window covering most of a display (Mission Control / App Exposé backdrop).
    /// Owners are resolved by bundleID -> PID, never by localized owner name.
    /// Bounds are already Quartz global points. Safe to call off-main.
    private nonisolated static func detectMissionControlBackdrop(displays: [DisplayInfo]) -> Bool {
        guard !displays.isEmpty else { return false }
        var ownerPIDs = Set<pid_t>()
        for bundleID in ["com.apple.dock", "com.apple.WindowManager"] {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                ownerPIDs.insert(app.processIdentifier)
            }
        }
        guard !ownerPIDs.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for entry in list {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPIDs.contains(pid),
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  (18...20).contains(layer),
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            for display in displays {
                let inter = bounds.intersection(display.bounds)
                guard !inter.isNull else { continue }
                let covered = (inter.width * inter.height) / (display.bounds.width * display.bounds.height)
                if covered >= 0.7 { return true }
            }
        }
        return false
    }

    private func setActive(_ active: Bool) {
        guard active != isMissionControlActive else { return }
        isMissionControlActive = active
        sceneGeneration &+= 1
        hoverGeneration &+= 1
        if !active {
            sceneConfirmCount = 0
            setHoveredWindow(nil)
            hideCloseButton()
        }
        onMissionControlStateChanged?(active)
    }

    /// Single source of truth for the verified hover target; publishes tap policy on change.
    private func setHoveredWindow(_ window: WindowDescriptor?) {
        guard hoveredWindow?.id != window?.id else { return }
        hoveredWindow = window
        AppCoordinator.shared.setMissionControlVerifiedTarget(window != nil)
    }

    // MARK: - Hover matching

    /// Resolve the on-screen window thumbnail under `point` (Quartz coords).
    /// Candidate enumeration AND Dock AX disambiguation run off the MainActor;
    /// every hover/scene change bumps `hoverGeneration` to invalidate stale work.
    private func updateHover(at point: CGPoint) {
        guard isMissionControlActive else { return }
        hoverGeneration &+= 1
        let generation = hoverGeneration
        let snap = DisplayCache.shared.snapshot
        Task { @MainActor in
            // WindowIndex + CGWindowList hover matching OFF the MainActor.
            let candidates = await AXExecutor.shared.run { () -> [WindowDescriptor] in
                WindowIndex.shared.visibleWindows(displays: snap).filter { desc in
                    desc.frame?.contains(point) == true
                }
            }
            guard self.hoverGeneration == generation, self.isMissionControlActive else { return }

            // Keep hover alive while the pointer is on the floating × panel itself.
            let onClosePanel = self.closePanelQuartzFrame?
                .insetBy(dx: -4, dy: -4).contains(point) == true
            guard let first = candidates.first else {
                if onClosePanel, self.hoveredWindow != nil { return }
                self.setHoveredWindow(nil)
                self.hideCloseButton()
                return
            }
            if candidates.count == 1 {
                self.applyHover(first)
                return
            }
            // Ambiguous overlap — show topmost immediately, refine via Dock AX asynchronously.
            self.applyHover(first)
            let pointCopy = point
            Task { @MainActor in
                guard let dockFrame = await self.dockThumbnailFrame(containing: pointCopy),
                      self.hoverGeneration == generation,
                      self.isMissionControlActive else { return }
                let best = candidates.max { a, b in
                    iou(a.frame ?? .zero, dockFrame) < iou(b.frame ?? .zero, dockFrame)
                }
                if let best { self.applyHover(best) }
            }
        }
    }

    private func applyHover(_ window: WindowDescriptor) {
        guard window.id != hoveredWindow?.id || closePanel == nil else {
            positionCloseButton(for: window)
            return
        }
        setHoveredWindow(window)
        positionCloseButton(for: window)
    }

    private func positionCloseButton(for window: WindowDescriptor) {
        guard let frame = window.frame, let panel = ensureClosePanel() else {
            hideCloseButton()
            return
        }
        let snap = DisplayCache.shared.snapshot
        // Top-left corner of the thumbnail, half overlapping, in AppKit coords.
        let appKit = ScreenGeometry.quartzToAppKit(frame, appKitFlipY: snap.appKitFlipY)
        let size = CGSize(width: 30, height: 30)
        let origin = CGPoint(x: appKit.minX - 6, y: appKit.maxY - size.height + 6)
        let panelFrame = NSRect(origin: origin, size: size)
        panel.setFrame(panelFrame, display: false)
        panel.orderFrontRegardless()
        // Publish the Quartz frame so hover matching keeps the × target alive.
        closePanelQuartzFrame = ScreenGeometry.appKitToQuartz(panelFrame, appKitFlipY: snap.appKitFlipY)
    }

    private func ensureClosePanel() -> MissionClosePanel? {
        if closePanel == nil {
            let panel = MissionClosePanel { [weak self] in
                self?.closeHoveredWindow(quitApp: false)
            }
            closePanel = panel
        }
        return closePanel
    }

    private func hideCloseButton() {
        closePanel?.orderOut(nil)
        closePanelQuartzFrame = nil
    }

    // MARK: - Close / quit execution

    /// Revalidate Mission Control is STILL active in the exact same `sceneGeneration` before any close/quit:
    /// - On the visible `×` button, revalidates the scene and acts on `hoveredWindow`.
    /// - Otherwise revalidates the scene AND requires an unambiguous unique hit-test at `location`.
    private func closeAt(location: CGPoint, quitApp: Bool) {
        guard isMissionControlActive else { return }
        if let win = hoveredWindow, closePanelQuartzFrame?.contains(location) == true {
            revalidateAndExecute(window: win, quitApp: quitApp)
            return
        }
        let snap = DisplayCache.shared.snapshot
        let capturedSceneGen = sceneGeneration
        Task { @MainActor in
            let result = await AXExecutor.shared.run { () -> (stillInMC: Bool, candidates: [WindowDescriptor]) in
                guard Self.detectMissionControlBackdrop(displays: snap.displays) else {
                    return (false, [])
                }
                let matches = WindowIndex.shared.visibleWindows(displays: snap).filter { desc in
                    desc.frame?.contains(location) == true
                }
                return (true, matches)
            }
            // Discard stale completions without ever deactivating a newer Mission Control scene!
            guard self.sceneGeneration == capturedSceneGen else { return }
            guard self.isMissionControlActive, result.stillInMC else {
                self.setActive(false)
                return
            }
            guard result.candidates.count == 1, let win = result.candidates.first else {
                self.setHoveredWindow(nil)
                self.hideCloseButton()
                return
            }
            quitApp ? self.quitWindowApp(win) : self.closeWindow(win)
        }
    }

    private func closeHoveredWindow(quitApp: Bool) {
        guard isMissionControlActive, let win = hoveredWindow else { return }
        revalidateAndExecute(window: win, quitApp: quitApp)
    }

    private func revalidateAndExecute(window win: WindowDescriptor, quitApp: Bool) {
        let snap = DisplayCache.shared.snapshot
        let capturedSceneGen = sceneGeneration
        let expectedID = win.id
        Task { @MainActor in
            let stillInMC = await AXExecutor.shared.run {
                Self.detectMissionControlBackdrop(displays: snap.displays)
            }
            guard self.sceneGeneration == capturedSceneGen else { return }
            guard self.isMissionControlActive, stillInMC else {
                self.setActive(false)
                return
            }
            guard self.hoveredWindow?.id == expectedID else { return }
            quitApp ? self.quitWindowApp(win) : self.closeWindow(win)
        }
    }

    /// Close a uniquely matched window, then run bounded post-close confirmation
    /// (`AXExecutor.checkWindowExistence == .missing`) so save sheets are respected
    /// and rapid closes never hit a stale window.
    private func closeWindow(_ win: WindowDescriptor) {
        guard !isClosingWindow else { return }
        isClosingWindow = true
        let id = win.id
        Task { @MainActor in
            defer { self.isClosingWindow = false }
            let sent = await WindowEngine.shared.executeCommand(.close(id), allowReflow: true)
            guard sent else {
                // Command never reached AX — drop the stale match and re-resolve.
                if self.hoveredWindow?.id == id {
                    self.setHoveredWindow(nil)
                    self.hideCloseButton()
                }
                self.updateHover(at: self.lastMotionPoint)
                return
            }
            // Bounded confirmation: poll up to ~900ms for confirmed disappearance.
            for _ in 0..<6 {
                try? await Task.sleep(for: .milliseconds(150))
                let state = await AXExecutor.shared.run {
                    AXExecutor.shared.checkWindowExistence(id)
                }
                if state == .missing { break }
            }
            // Drop the stale match so the next motion/shortcut re-resolves fresh
            // (window indices shift after every close).
            if self.hoveredWindow?.id == id {
                self.setHoveredWindow(nil)
                self.hideCloseButton()
            }
            // Re-resolve under the last known pointer so the `×` follows the next thumbnail.
            self.updateHover(at: self.lastMotionPoint)
        }
    }

    private func quitWindowApp(_ win: WindowDescriptor) {
        let owner = win.owner
        setHoveredWindow(nil)
        hideCloseButton()
        Task { @MainActor in
            _ = await WindowEngine.shared.executeCommand(.quitApp(owner))
        }
    }

    // MARK: - Bounded Dock AX thumbnail inspection

    /// Read Dock's AX children (Mission Control thumbnail groups), bounded to
    /// `dockThumbnailLimit` elements with a single batched attribute read, and
    /// return the frame containing `point`. Runs off-main via `AXExecutor`.
    private func dockThumbnailFrame(containing point: CGPoint) async -> CGRect? {
        guard let dockPID = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.dock")
            .first?.processIdentifier else { return nil }
        let limit = Self.dockThumbnailLimit
        return await AXExecutor.shared.run { () -> CGRect? in
            let appEl = AXUIElementCreateApplication(dockPID)
            AXUIElementSetMessagingTimeout(appEl, 0.1)
            var childrenRef: CFTypeRef?
            let attr = "AXChildren" as CFString
            guard AXUIElementCopyAttributeValue(appEl, attr, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else { return nil }
            let attrs: [CFString] = [kAXPositionAttribute as CFString, kAXSizeAttribute as CFString]
            for child in children.prefix(limit) {
                AXUIElementSetMessagingTimeout(child, 0.1)
                var valuesRef: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(child, attrs as CFArray, [], &valuesRef) == .success,
                      let values = valuesRef as? [AnyObject], values.count == 2,
                      CFGetTypeID(values[0]) == AXValueGetTypeID(),
                      CFGetTypeID(values[1]) == AXValueGetTypeID() else { continue }
                var pt = CGPoint.zero
                var sz = CGSize.zero
                guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &pt),
                      AXValueGetValue(values[1] as! AXValue, .cgSize, &sz) else { continue }
                let frame = CGRect(origin: pt, size: sz)
                // Skip degenerate/non-thumbnail groups.
                guard frame.width > 80, frame.height > 60 else { continue }
                if frame.contains(point) { return frame }
            }
            return nil
        }
    }
}

// MARK: - Geometry helper

private func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let inter = a.intersection(b)
    guard !inter.isNull else { return 0 }
    let interArea = inter.width * inter.height
    let union = a.width * a.height + b.width * b.height - interArea
    return union > 0 ? interArea / union : 0
}

// MARK: - Close button panel

/// `.screenSaver`-level borderless panel hosting the glass red `×` button.
private final class MissionClosePanel: NSPanel {
    init(onClose: @escaping () -> Void) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 30, height: 30),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false

        let button = HoverCloseButton()
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.92).cgColor
        button.layer?.cornerRadius = 15
        button.layer?.borderWidth = 1
        button.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        button.translatesAutoresizingMaskIntoConstraints = false
        button.onClick = onClose

        let glyph = NSTextField(labelWithString: "×")
        glyph.font = .systemFont(ofSize: 17, weight: .bold)
        glyph.textColor = .white
        glyph.alignment = .center
        glyph.isBezeled = false
        glyph.isEditable = false
        glyph.drawsBackground = false
        glyph.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(glyph)

        contentView = button
        NSLayoutConstraint.activate([
            glyph.centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 0.5),
            glyph.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: 0.5),
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class HoverCloseButton: NSView {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.systemRed.cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.92).cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }
}

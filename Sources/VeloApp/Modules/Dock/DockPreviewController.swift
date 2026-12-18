import Cocoa
import VeloCore

/// Floating Dock preview controller: glassmorphic window cards with live thumbnails,
/// hover close, click-to-focus, and scroll-to-minimize gestures.
@MainActor
public final class DockPreviewController {
    public static let shared = DockPreviewController()

    public var isVisible: Bool { panel?.isVisible ?? false }

    private var panel: DockPreviewPanel?
    private var contentView: DockPreviewContentView?
    private var currentPanelSize: CGSize = .zero

    private var hoverTimer: Timer?
    private var hoverResolveInFlight = false
    private var pendingHoverLocation: CGPoint?
    private var hideTimer: Timer?
    private var latestGeneration: UInt64 = 0
    private var hoverEpoch: UInt64 = 0
    private var dismissedAt: CGPoint?
    private var settingsObserver: NSObjectProtocol?

    private var isPointerInDockZone = false
    private var currentItem: DockHoveredItem?
    private var currentPID: pid_t?
    private var currentWindows: [WindowDescriptor] = []
    private var cards: [WindowID: DockPreviewCardView] = [:]
    private var hoveredWindowID: WindowID?
    /// Quartz frame of the visible preview panel (`nil` while hidden).
    public private(set) var panelFrameQuartz: CGRect?

    private var lastWindowRefresh: TimeInterval = 0
    private var scrollAccumulator: CGFloat = 0

    private let hoverDebounceSeconds: TimeInterval = 0.045
    private let hideGraceSeconds: TimeInterval = 0.22
    private let scrollThreshold: CGFloat = 18
    private let cardSize = CGSize(width: 248, height: 182)
    private let thumbnailTargetSize = CGSize(width: 232, height: 138)
    private let cardSpacing: CGFloat = 10
    private let contentPadding: CGFloat = 10

    private init() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !SettingsStore.shared.config.dockPreviewEnabled else { return }
                self.hide()
            }
        }
    }

    func pauseForDrag() {
        cancelHide()
        hoverResolveInFlight = false
        pendingHoverLocation = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
        hoverEpoch &+= 1
    }

    public func handleIntent(_ intent: TapIntent) {
        guard !PreviewDrag.shared.tracking else { return }
        switch intent {
        case .dockHover(let location, _, let generation):
            handleDockHover(location: location, generation: generation)
        case .dockHoverExit(let generation):
            latestGeneration = max(latestGeneration, generation)
            dismissedAt = nil
            isPointerInDockZone = false
            scheduleHide()
        case .dockPreviewScroll(let deltaY, let location, let generation):
            latestGeneration = max(latestGeneration, generation)
            handlePreviewScroll(deltaY: deltaY, location: location)
        default:
            break
        }
    }

    private var predictor = DockPrediction()
    private var warming: Task<Void, Never>?

    private func predict(_ motion: CoalescedMotion) {
        let displays = DisplayCache.shared.snapshot
        guard !isVisible, SettingsStore.shared.config.dockPreviewEnabled,
              let screen = displays.display(containing: motion.location) else { return }
        guard displays.hasDockEdge(screen) else { warming?.cancel(); return }
        switch predictor.sample(motion, on: screen) {
        case .keep: break
        case .cancel: warming?.cancel()
        case .warm(let point):
            warming?.cancel()
            let safe = SafeModeController.shared
            guard !(safe.enabled && safe.policy.usesTitles), ThumbnailCache.shared.hasScreenRecordingPermission else { return }
            warming = Task {
                let window = await Task.detached(priority: .utility) { () -> WindowDescriptor? in
                    guard let item = DockInspector.shared.itemAt(quartzPoint: point, runningApplicationsOnly: true),
                          let pid = item.runningPID,
                          !SettingsStore.shared.isExcluded(bundleID: item.bundleID, in: .dock),
                          let app = NSRunningApplication(processIdentifier: pid) else { return nil }
                    return WindowIndex.shared.visibleWindows(displays: displays).first { $0.owner.pid == app.processIdentifier }
                }.value
                guard !Task.isCancelled, let window, !safe.protects(window), let id = window.cgID,
                      !ThumbnailCache.shared.isWarmEntryFresh(for: id, targetSize: thumbnailTargetSize) else { return }
                _ = await ThumbnailCache.shared.thumbnail(for: window, targetSize: thumbnailTargetSize,
                                                           scale: screen.backingScale, prewarm: true)
            }
        }
    }

    public func handleMotion(_ motion: CoalescedMotion) {
        guard !PreviewDrag.shared.tracking else { return }
        predict(motion)
        latestGeneration = max(latestGeneration, motion.generation)
        guard isVisible else { return }
        if let frame = panelFrameQuartz,
           frame.insetBy(dx: -6, dy: -6).contains(motion.location) {
            cancelHide()
            return
        }
        if isPointerInDockZone {
            cancelHide()
            return
        }
        // scheduleHide is armed only once per exit; repeated outside motion must not restart it.
        scheduleHide()
    }

    public func hide() {
        warming?.cancel()
        predictor = DockPrediction()
        hoverEpoch &+= 1
        hoverTimer?.invalidate()
        hoverTimer = nil
        hideTimer?.invalidate()
        hideTimer = nil
        hoverResolveInFlight = false
        pendingHoverLocation = nil
        panel?.orderOut(nil)
        // Release decoded thumbnails & card views so a hidden panel retains no bitmaps.
        for card in cards.values { card.setThumbnail(nil) }
        cards.removeAll(keepingCapacity: true)
        contentView?.clear()
        currentItem = nil
        currentPID = nil
        currentWindows.removeAll(keepingCapacity: true)
        hoveredWindowID = nil
        panelFrameQuartz = nil
        AppCoordinator.shared.setDockPreviewPanelRect(.zero)
        isPointerInDockZone = false
        scrollAccumulator = 0
    }

    public func dismissForDockClick(at location: CGPoint) {
        dismissedAt = location
        hide()
    }

    // MARK: - Dock hover pipeline

    private func handleDockHover(location: CGPoint, generation: UInt64) {
        guard SettingsStore.shared.config.dockPreviewEnabled else {
            hide()
            return
        }
        if let dismissedAt {
            guard hypot(location.x - dismissedAt.x, location.y - dismissedAt.y) > DockClickToggle.maximumDisplacement else { return }
            self.dismissedAt = nil
        }
        isPointerInDockZone = true
        latestGeneration = max(latestGeneration, generation)
        cancelHide()

        // Coalesce the 32ms tap stream into ONE pending location + ONE 45ms timer;
        // never cancel/restart the timer on every motion event.
        pendingHoverLocation = location
        armHoverTimer()
    }

    private func armHoverTimer() {
        guard hoverTimer == nil else { return }
        let epoch = hoverEpoch
        hoverTimer = Timer.scheduledTimer(withTimeInterval: hoverDebounceSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.hoverEpoch == epoch else { return }
                self.fireHoverResolve()
            }
        }
    }

    private func fireHoverResolve() {
        hoverTimer = nil
        guard let point = pendingHoverLocation, !hoverResolveInFlight else { return }
        pendingHoverLocation = nil
        hoverResolveInFlight = true
        let generation = latestGeneration
        let epoch = hoverEpoch
        Task { @MainActor [weak self] in
            guard let self, self.hoverEpoch == epoch else { return }
            await self.resolveHover(point: point, generation: generation, epoch: epoch)
            guard self.hoverEpoch == epoch else { return }
            self.hoverResolveInFlight = false
            // A newer hover location may have arrived while the AX resolve was in flight.
            if self.pendingHoverLocation != nil { self.armHoverTimer() }
        }
    }

    private func resolveHover(point: CGPoint, generation: UInt64, epoch: UInt64) async {
        guard epoch == hoverEpoch, generation == latestGeneration, isPointerInDockZone else { return }

        let item = await AXExecutor.shared.run {
            DockInspector.shared.itemAt(quartzPoint: point)
        }
        guard epoch == hoverEpoch, generation == latestGeneration, isPointerInDockZone else { return }

        guard let item, let pid = item.runningPID, pid != ProcessInfo.processInfo.processIdentifier,
              !SettingsStore.shared.isExcluded(bundleID: item.bundleID, in: .dock) else {
            if isVisible { hide() }
            return
        }

        let displays = DisplayCache.shared.snapshot
        let now = ProcessInfo.processInfo.systemUptime
        let shouldRefreshWindows = currentPID != pid || !isVisible || (now - lastWindowRefresh) > 1.0

        if currentPID == pid, isVisible, !shouldRefreshWindows {
            currentItem = item
            positionPanel(for: item, size: currentPanelSize, displays: displays)
            return
        }

        let windows = await AXExecutor.shared.run { () -> [WindowDescriptor] in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return [] }
            return AXExecutor.shared.windows(for: app, displays: displays)
        }
        guard epoch == hoverEpoch, generation == latestGeneration, isPointerInDockZone else { return }

        guard !windows.isEmpty else {
            if isVisible { hide() }
            return
        }

        lastWindowRefresh = ProcessInfo.processInfo.systemUptime
        currentItem = item
        if currentPID == pid, isVisible, windows == currentWindows {
            positionPanel(for: item, size: currentPanelSize, displays: displays)
            return
        }
        currentPID = pid
        currentWindows = windows
        showPreview(item: item, windows: windows, displays: displays)
    }

    // MARK: - Preview presentation

    private func showPreview(item: DockHoveredItem, windows: [WindowDescriptor], displays: DisplaySnapshot) {
        ensurePanel()
        guard let panel, let contentView else { return }

        contentView.clear()
        cards.removeAll(keepingCapacity: true)
        hoveredWindowID = nil
        scrollAccumulator = 0

        let layout = makeLayout(windowCount: windows.count, item: item, displays: displays)
        currentPanelSize = layout.panelSize
        positionPanel(for: item, size: layout.panelSize, displays: displays)

        let scale = displayScale(for: item, displays: displays)

        if layout.isGrid {
            // Scroll-wheel minimize is disabled when the grid overflows its visible
            // rows: the wheel must keep scrolling the NSScrollView instead.
            let scrollMinimize = windows.count <= layout.columns * layout.visibleRows
            layoutGrid(contentView: contentView, windows: windows, layout: layout, scale: scale, scrollMinimize: scrollMinimize)
        } else {
            layoutStrip(contentView: contentView, windows: windows, layout: layout, scale: scale)
        }

        panel.orderFrontRegardless()
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let panel = DockPreviewPanel(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 202),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true

        let content = DockPreviewContentView(frame: CGRect(x: 0, y: 0, width: 320, height: 202))
        content.autoresizingMask = [.width, .height]
        panel.contentView = content
        self.panel = panel
        self.contentView = content
    }

    private struct PreviewLayout {
        var panelSize: CGSize
        var documentSize: CGSize
        var isGrid: Bool
        var columns: Int
        var rows: Int
        var visibleRows: Int
    }

    private func makeLayout(windowCount: Int, item: DockHoveredItem, displays: DisplaySnapshot) -> PreviewLayout {
        let count = max(1, windowCount)
        let spacing = cardSpacing
        let padding = contentPadding
        let iconCenter = CGPoint(x: item.iconFrameQuartz.midX, y: item.iconFrameQuartz.midY)
        let display = displays.display(containing: iconCenter)
            ?? displays.display(for: item.iconFrameQuartz)
            ?? displays.primary
        let availableWidth = max(cardSize.width + padding * 2, (display?.visibleFrame.width ?? 1440) - 48)
        let maxStripColumns = max(1, min(4, Int((availableWidth - padding * 2 + spacing) / (cardSize.width + spacing))))

        if count <= maxStripColumns {
            let width = padding * 2 + CGFloat(count) * cardSize.width + CGFloat(count - 1) * spacing
            let height = padding * 2 + cardSize.height
            return PreviewLayout(
                panelSize: CGSize(width: width, height: height),
                documentSize: CGSize(width: width, height: height),
                isGrid: false,
                columns: count,
                rows: 1,
                visibleRows: 1
            )
        }
        let columns = maxStripColumns
        let rows = Int(ceil(Double(count) / Double(columns)))
        let availableHeight = (display?.visibleFrame.height ?? 900) - 48
        let visibleRows = max(1, min(2, Int((availableHeight - padding * 2 + spacing) / (cardSize.height + spacing))))
        let width = padding * 2 + CGFloat(columns) * cardSize.width + CGFloat(columns - 1) * spacing
        let visibleHeight = padding * 2 + CGFloat(visibleRows) * cardSize.height + CGFloat(visibleRows - 1) * spacing
        let documentHeight = padding * 2 + CGFloat(rows) * cardSize.height + CGFloat(rows - 1) * spacing
        return PreviewLayout(
            panelSize: CGSize(width: width, height: visibleHeight),
            documentSize: CGSize(width: width, height: documentHeight),
            isGrid: true,
            columns: columns,
            rows: rows,
            visibleRows: visibleRows
        )
    }

    private func layoutStrip(
        contentView: DockPreviewContentView,
        windows: [WindowDescriptor],
        layout: PreviewLayout,
        scale: CGFloat
    ) {
        for (index, window) in windows.enumerated() {
            let x = contentPadding + CGFloat(index) * (cardSize.width + cardSpacing)
            let y = (layout.panelSize.height - cardSize.height) * 0.5
            let card = makeCard(window: window, frame: CGRect(x: x, y: y, width: cardSize.width, height: cardSize.height), scale: scale)
            contentView.addSubview(card)
            contentView.register(card)
            cards[window.id] = card
        }
    }

    private func layoutGrid(
        contentView: DockPreviewContentView,
        windows: [WindowDescriptor],
        layout: PreviewLayout,
        scale: CGFloat,
        scrollMinimize: Bool
    ) {
        let scrollView = NSScrollView(frame: CGRect(origin: .zero, size: layout.panelSize))
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = layout.rows > layout.visibleRows
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.autoresizingMask = [.width, .height]

        let document = DockPreviewDocumentView(frame: CGRect(origin: .zero, size: layout.documentSize))
        document.autoresizingMask = [.width, .height]
        scrollView.documentView = document
        contentView.addSubview(scrollView)
        contentView.installScrollView(scrollView, document: document)

        for (index, window) in windows.enumerated() {
            let column = index % layout.columns
            let row = index / layout.columns
            let x = contentPadding + CGFloat(column) * (cardSize.width + cardSpacing)
            let y = contentPadding + CGFloat(row) * (cardSize.height + cardSpacing)
            let card = makeCard(window: window, frame: CGRect(x: x, y: y, width: cardSize.width, height: cardSize.height), scale: scale)
            card.scrollMinimizeEnabled = scrollMinimize
            document.addSubview(card)
            contentView.register(card)
            cards[window.id] = card
        }
    }

    private func makeCard(window: WindowDescriptor, frame: CGRect, scale: CGFloat) -> DockPreviewCardView {
        let card = DockPreviewCardView(frame: frame, window: window)
        SnapGroupController.shared.attach(to: card, id: window.id)
        card.onActivate = { [weak self] win in
            self?.activate(window: win)
        }
        card.onClose = { [weak self] win in
            self?.close(window: win)
        }
        card.onScroll = { [weak self] win, deltaY in
            self?.applyScroll(deltaY: deltaY, to: win.id)
        }
        card.onHover = { [weak self] win, hovered in
            guard let self else { return }
            if hovered {
                self.hoveredWindowID = win.id
                self.scrollAccumulator = 0
            } else if self.hoveredWindowID == win.id {
                self.hoveredWindowID = nil
                self.scrollAccumulator = 0
            }
        }
        configureThumbnail(for: card, window: window, scale: scale)
        return card
    }

    private func configureThumbnail(for card: DockPreviewCardView, window: WindowDescriptor, scale: CGFloat) {
        let targetSize = thumbnailTargetSize
        let fallback = ThumbnailCache.shared.appIcon(for: window.owner.pid)
        card.setAppIcon(fallback)
        if SafeModeController.shared.protects(window) {
            card.mask()
            return
        }
        card.setThumbnail(fallback, isFallbackIcon: true)
        guard let cgID = window.cgID, cgID != 0 else { return }
        let warm = ThumbnailCache.shared.cachedThumbnail(for: cgID, targetSize: targetSize, dock: true)
        if let warm { card.setThumbnail(warm, isFallbackIcon: false) }
        // A warm-but-stale entry still gets an async refresh kicked off.
        guard warm == nil || !ThumbnailCache.shared.isWarmEntryFresh(for: cgID, targetSize: targetSize) else { return }
        let windowID = window.id
        Task { @MainActor [weak self, weak card] in
            let image = await ThumbnailCache.shared.thumbnail(
                for: window,
                targetSize: targetSize,
                scale: scale,
                fallbackIcon: fallback
            )
            guard let self, let card, self.cards[windowID] === card else { return }
            card.setThumbnail(image, isFallbackIcon: image === fallback)
        }
    }

    private func activate(window: WindowDescriptor) {
        Task { @MainActor in
            await SnapGroupController.shared.activate(window.id)
            hide()
        }
    }

    private func close(window: WindowDescriptor) {
        Task { @MainActor in
            let succeeded = await WindowEngine.shared.executeCommand(.close(window.id))
            guard succeeded else { return }
            removeCard(for: window.id)
        }
    }

    private func removeCard(for id: WindowID) {
        cards.removeValue(forKey: id)?.removeFromSuperview()
        currentWindows.removeAll { $0.id == id }
        hoveredWindowID = nil
        scrollAccumulator = 0
        if currentWindows.isEmpty {
            hide()
        } else if let item = currentItem {
            showPreview(item: item, windows: currentWindows, displays: DisplayCache.shared.snapshot)
        }
    }

    private func applyScroll(deltaY: CGFloat, to windowID: WindowID) {
        scrollAccumulator += deltaY
        if scrollAccumulator >= scrollThreshold {
            scrollAccumulator = 0
            scrollUp(windowID: windowID)
        } else if scrollAccumulator <= -scrollThreshold {
            scrollAccumulator = 0
            scrollDown(windowID: windowID)
        }
    }

    private func scrollDown(windowID: WindowID) {
        guard let card = cards[windowID] else { return }
        guard !card.isMinimized else { return }
        Task { @MainActor [weak self, weak card] in
            let succeeded = await WindowEngine.shared.executeCommand(.minimize(windowID))
            // Update the badge ONLY after the command is confirmed.
            guard succeeded, let self, let card, self.cards[windowID] === card else { return }
            card.setMinimized(true)
        }
    }

    private func scrollUp(windowID: WindowID) {
        guard let card = cards[windowID] else { return }
        guard card.isMinimized else { return }
        Task { @MainActor [weak self, weak card] in
            let succeeded = await WindowEngine.shared.executeCommand(.focus(windowID))
            guard succeeded, let self, let card, self.cards[windowID] === card else { return }
            card.setMinimized(false)
        }
    }

    private func handlePreviewScroll(deltaY: CGFloat, location: CGPoint) {
        // Respect the overflow grid guard (scrollable grids let NSScrollView own the wheel).
        guard isVisible, !currentWindows.isEmpty else { return }
        var targetID = hoveredWindowID
        if targetID == nil, let frame = panelFrameQuartz, frame.contains(location),
           let contentView,
           let card = contentView.card(at: contentPoint(for: location, panelFrame: frame)) {
            targetID = card.descriptor.id
        }
        guard let targetID, let card = cards[targetID], card.scrollMinimizeEnabled else { return }
        applyScroll(deltaY: deltaY, to: targetID)
    }

    private func contentPoint(for quartzPoint: CGPoint, panelFrame: CGRect) -> CGPoint {
        // DockPreviewContentView is flipped (top-left origin), matching Quartz axes.
        CGPoint(
            x: quartzPoint.x - panelFrame.minX,
            y: quartzPoint.y - panelFrame.minY
        )
    }

    // MARK: - Geometry

    private func positionPanel(for item: DockHoveredItem, size: CGSize, displays: DisplaySnapshot) {
        guard let panel else { return }
        let iconCenter = CGPoint(x: item.iconFrameQuartz.midX, y: item.iconFrameQuartz.midY)
        let display = displays.display(containing: iconCenter)
            ?? displays.display(for: item.iconFrameQuartz)
            ?? displays.primary
        let visible = display?.visibleFrame ?? displays.primary?.visibleFrame ?? item.iconFrameQuartz
        let gap: CGFloat = 10

        var x: CGFloat
        var y: CGFloat
        switch display?.dockEdge ?? .bottom {
        case .left:
            x = item.iconFrameQuartz.maxX + gap
            y = item.iconFrameQuartz.midY - size.height * 0.5
        case .right:
            x = item.iconFrameQuartz.minX - size.width - gap
            y = item.iconFrameQuartz.midY - size.height * 0.5
        case .bottom, .unknown:
            x = item.iconFrameQuartz.midX - size.width * 0.5
            y = item.iconFrameQuartz.minY - size.height - gap
        }

        let minX = visible.minX + 8
        let maxX = visible.maxX - size.width - 8
        let minY = visible.minY + 8
        let maxY = visible.maxY - size.height - 8
        x = ScreenGeometry.clamp(x, min: minX, max: maxX)
        y = ScreenGeometry.clamp(y, min: minY, max: maxY)

        let quartzRect = CGRect(x: x, y: y, width: size.width, height: size.height)
        panelFrameQuartz = quartzRect
        AppCoordinator.shared.setDockPreviewPanelRect(quartzRect)
        let appKitRect = ScreenGeometry.quartzToAppKit(quartzRect, appKitFlipY: displays.appKitFlipY)
        panel.setFrame(appKitRect, display: true, animate: false)
    }

    private func displayScale(for item: DockHoveredItem, displays: DisplaySnapshot) -> CGFloat {
        let center = CGPoint(x: item.iconFrameQuartz.midX, y: item.iconFrameQuartz.midY)
        return displays.display(containing: center)?.backingScale
            ?? displays.display(for: item.iconFrameQuartz)?.backingScale
            ?? displays.primary?.backingScale
            ?? 2
    }

    // MARK: - Dismiss timing

    private func cancelHide() {
        hideTimer?.invalidate()
        hideTimer = nil
    }

    /// Arms the 220ms hide timer at most once per dock/panel exit.
    /// Subsequent outside motion events reuse the pending timer instead of restarting it.
    private func scheduleHide() {
        guard !PreviewDrag.shared.tracking, isVisible, hideTimer == nil else { return }
        let epoch = hoverEpoch
        hideTimer = Timer.scheduledTimer(withTimeInterval: hideGraceSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.hoverEpoch == epoch else { return }
                self.fireHideCheck()
            }
        }
    }

    private func fireHideCheck() {
        hideTimer = nil
        guard isVisible, !isPointerInDockZone else { return }
        if let frame = panelFrameQuartz {
            let mouseQuartz = ScreenGeometry.appKitToQuartz(
                NSEvent.mouseLocation,
                appKitFlipY: DisplayCache.shared.snapshot.appKitFlipY
            )
            if frame.insetBy(dx: -6, dy: -6).contains(mouseQuartz) {
                scheduleHide()
                return
            }
        }
        hide()
    }
}

// MARK: - Private AppKit views

@MainActor
private final class DockPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class DockPreviewContentView: NSVisualEffectView {
    private(set) var cards: [DockPreviewCardView] = []
    private weak var scrollView: NSScrollView?
    private weak var documentView: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    func clear() {
        cards.removeAll(keepingCapacity: true)
        scrollView?.removeFromSuperview()
        scrollView = nil
        documentView = nil
        subviews.forEach { $0.removeFromSuperview() }
    }

    func installScrollView(_ scrollView: NSScrollView, document: NSView) {
        self.scrollView = scrollView
        self.documentView = document
    }

    func register(_ card: DockPreviewCardView) {
        cards.append(card)
    }

    func card(at point: CGPoint) -> DockPreviewCardView? {
        if let scrollView, let documentView {
            let clipView = scrollView.contentView
            let clipPoint = clipView.convert(point, from: self)
            guard clipView.bounds.contains(clipPoint) else { return nil }
            let documentPoint = documentView.convert(clipPoint, from: clipView)
            return cards.first { $0.frame.contains(documentPoint) }
        }
        return cards.first { $0.frame.contains(point) }
    }
}

@MainActor
private final class DockPreviewDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class DockPreviewCardView: NSView {
    let descriptor: WindowDescriptor
    var isMinimized: Bool

    var onActivate: (@MainActor (WindowDescriptor) -> Void)?
    var onClose: (@MainActor (WindowDescriptor) -> Void)?
    var onScroll: (@MainActor (WindowDescriptor, CGFloat) -> Void)?
    var onHover: (@MainActor (WindowDescriptor, Bool) -> Void)?

    private let appIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let minimizedBadge = NSView()
    private let minimizedBadgeLabel = NSTextField(labelWithString: L10n.text("window.minimized"))
    private let closeButton = VeloCloseButton(style: .cardHeader)
    private let thumbnailContainer = NSView()
    private let thumbnailView = NSImageView()
    private var isFallbackThumbnail = true
    private var isHovered = false
    /// When false (overflowing grid), scroll-wheel events pass through to the NSScrollView.
    var scrollMinimizeEnabled = true

    init(frame frameRect: NSRect, window: WindowDescriptor) {
        self.descriptor = window
        self.isMinimized = window.state.isMinimized
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = true
        updateAppearance()
        configureSubviews()
        setMinimized(isMinimized)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    /// First click on the non-activating panel must reach the card immediately.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Decorative subviews (thumbnail, labels, badge) never consume clicks:
    /// hits on them are re-targeted to the card, while the close button keeps its target.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === closeButton || hit.isDescendant(of: closeButton) { return closeButton }
        return self
    }

    private func configureSubviews() {
        appIconView.imageScaling = .scaleProportionallyUpOrDown
        appIconView.imageAlignment = .alignCenter
        addSubview(appIconView)

        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = NSColor.white.withAlphaComponent(0.92)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        let fallbackName = NSRunningApplication(processIdentifier: descriptor.owner.pid)?.localizedName
            ?? descriptor.owner.bundleID
        titleLabel.stringValue = SafeModeController.shared.protects(descriptor)
            ? SafeModeController.shared.policy.redactedTitle(appName: fallbackName)
            : SnapGroupController.shared.badge(descriptor.id) +
            (descriptor.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName)
        addSubview(titleLabel)

        minimizedBadge.wantsLayer = true
        minimizedBadge.layer?.cornerRadius = 4
        minimizedBadge.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        minimizedBadgeLabel.font = .systemFont(ofSize: 9, weight: .medium)
        minimizedBadgeLabel.textColor = NSColor.white.withAlphaComponent(0.75)
        minimizedBadgeLabel.alignment = .center
        minimizedBadge.addSubview(minimizedBadgeLabel)
        addSubview(minimizedBadge)

        closeButton.onClick = { [weak self] in
            guard let self else { return }
            self.onClose?(self.descriptor)
        }
        addSubview(closeButton)

        thumbnailContainer.wantsLayer = true
        thumbnailContainer.layer?.cornerRadius = 8
        thumbnailContainer.layer?.masksToBounds = true
        thumbnailContainer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        thumbnailContainer.layer?.borderWidth = 0.5
        thumbnailContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        addSubview(thumbnailContainer)

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.imageAlignment = .alignCenter
        thumbnailContainer.addSubview(thumbnailView)
    }

    override func layout() {
        super.layout()
        let sideInset: CGFloat = 8
        let headerY: CGFloat = 8
        let headerHeight: CGFloat = 22
        let closeSize: CGFloat = 20

        appIconView.frame = CGRect(x: sideInset + 2, y: headerY + (headerHeight - 16) * 0.5, width: 16, height: 16)
        closeButton.frame = CGRect(
            x: bounds.width - sideInset - closeSize,
            y: headerY + (headerHeight - closeSize) * 0.5,
            width: closeSize,
            height: closeSize
        )

        var titleMaxX = closeButton.frame.minX - 6
        if isMinimized {
            let badgeW = ceil(minimizedBadgeLabel.intrinsicContentSize.width) + 8
            let badgeH: CGFloat = 15
            minimizedBadge.frame = CGRect(
                x: titleMaxX - badgeW,
                y: headerY + (headerHeight - badgeH) * 0.5,
                width: badgeW,
                height: badgeH
            )
            minimizedBadgeLabel.frame = CGRect(x: 0, y: 1, width: badgeW, height: badgeH - 2)
            titleMaxX = minimizedBadge.frame.minX - 6
        } else {
            minimizedBadge.frame = .zero
        }

        let titleX = appIconView.frame.maxX + 6
        let titleHeight: CGFloat = 16
        titleLabel.frame = CGRect(
            x: titleX,
            y: headerY + (headerHeight - titleHeight) * 0.5,
            width: max(20, titleMaxX - titleX),
            height: titleHeight
        )

        let thumbY = headerY + headerHeight + 6
        let thumbFrame = CGRect(
            x: sideInset,
            y: thumbY,
            width: bounds.width - sideInset * 2,
            height: max(40, bounds.height - thumbY - sideInset)
        )
        thumbnailContainer.frame = thumbFrame
        layoutThumbnailImage()
    }

    private func layoutThumbnailImage() {
        let containerBounds = thumbnailContainer.bounds
        if isFallbackThumbnail {
            let iconSide: CGFloat = min(54, min(containerBounds.width, containerBounds.height) * 0.5)
            thumbnailView.frame = CGRect(
                x: (containerBounds.width - iconSide) * 0.5,
                y: (containerBounds.height - iconSide) * 0.5,
                width: iconSide,
                height: iconSide
            )
        } else {
            thumbnailView.frame = containerBounds
        }
    }

    func mask() {
        isFallbackThumbnail = false
        SafeModeController.shared.mask(thumbnailView, pid: descriptor.owner.pid)
        needsLayout = true
    }

    func setAppIcon(_ icon: NSImage?) {
        appIconView.image = icon
    }

    func setThumbnail(_ image: NSImage?, isFallbackIcon: Bool = false) {
        isFallbackThumbnail = isFallbackIcon || image == nil
        thumbnailView.image = image
        layoutThumbnailImage()
    }

    func setMinimized(_ minimized: Bool) {
        isMinimized = minimized
        minimizedBadge.isHidden = !minimized
        titleLabel.alphaValue = minimized ? 0.65 : 1.0
        thumbnailView.alphaValue = minimized ? 0.60 : 1.0
        needsLayout = true
    }

    private func updateAppearance() {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(isHovered ? 0.14 : 0.06).cgColor
        layer?.borderWidth = 0.75
        layer?.borderColor = (isHovered ? NSColor.white.withAlphaComponent(0.30) : NSColor.white.withAlphaComponent(0.10)).cgColor
        closeButton.setParentHovered(isHovered)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
        onHover?(descriptor, true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
        onHover?(descriptor, false)
    }

    override func mouseDown(with event: NSEvent) {
        PreviewDrag.shared.begin()
    }

    override func mouseDragged(with event: NSEvent) {
        PreviewDrag.shared.move(descriptor)
    }

    override func mouseUp(with event: NSEvent) {
        PreviewDrag.shared.end(descriptor) { onActivate?(descriptor) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard scrollMinimizeEnabled else {
            super.scrollWheel(with: event)
            return
        }
        guard event.momentumPhase == [] else { return }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 20
        onScroll?(descriptor, event.scrollingDeltaY * scale)
    }
}

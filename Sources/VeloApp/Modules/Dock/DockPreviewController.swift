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
    private let cardSize = CGSize(width: 132, height: 116)
    private let cardSpacing: CGFloat = 10
    private let contentPadding: CGFloat = 12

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

    public func handleIntent(_ intent: TapIntent) {
        switch intent {
        case .dockHover(let location, _, let generation):
            handleDockHover(location: location, generation: generation)
        case .dockHoverExit(let generation):
            latestGeneration = max(latestGeneration, generation)
            isPointerInDockZone = false
            scheduleHide()
        case .dockPreviewScroll(let deltaY, let location, let generation):
            latestGeneration = max(latestGeneration, generation)
            handlePreviewScroll(deltaY: deltaY, location: location)
        default:
            break
        }
    }

    public func handleMotion(_ motion: CoalescedMotion) {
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

    // MARK: - Dock hover pipeline

    private func handleDockHover(location: CGPoint, generation: UInt64) {
        guard SettingsStore.shared.config.dockPreviewEnabled else {
            hide()
            return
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
        hoverTimer = Timer.scheduledTimer(withTimeInterval: hoverDebounceSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.fireHoverResolve() }
        }
    }

    private func fireHoverResolve() {
        hoverTimer = nil
        guard let point = pendingHoverLocation, !hoverResolveInFlight else { return }
        pendingHoverLocation = nil
        hoverResolveInFlight = true
        let generation = latestGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.resolveHover(point: point, generation: generation)
            self.hoverResolveInFlight = false
            // A newer hover location may have arrived while the AX resolve was in flight.
            if self.pendingHoverLocation != nil { self.armHoverTimer() }
        }
    }

    private func resolveHover(point: CGPoint, generation: UInt64) async {
        guard generation == latestGeneration, isPointerInDockZone else { return }

        let item = await AXExecutor.shared.run {
            DockInspector.shared.itemAt(quartzPoint: point)
        }
        guard generation == latestGeneration, isPointerInDockZone else { return }

        guard let item, let pid = item.runningPID, pid != ProcessInfo.processInfo.processIdentifier else {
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
        guard generation == latestGeneration, isPointerInDockZone else { return }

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

        let layout = makeLayout(windowCount: windows.count)
        currentPanelSize = layout.panelSize
        positionPanel(for: item, size: layout.panelSize, displays: displays)

        let scale = displayScale(for: item, displays: displays)

        if layout.isGrid {
            // Scroll-wheel minimize is disabled when the grid overflows its 2 visible
            // rows (>10 cards): the wheel must keep scrolling the NSScrollView instead.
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
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true

        let content = DockPreviewContentView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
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

    private func makeLayout(windowCount: Int) -> PreviewLayout {
        let count = max(1, windowCount)
        let spacing = cardSpacing
        let padding = contentPadding
        if count <= 5 {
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
        let columns = 5
        let rows = Int(ceil(Double(count) / Double(columns)))
        let visibleRows = 2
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
        let targetSize = CGSize(width: 116, height: 62)
        let fallback = ThumbnailCache.shared.appIcon(for: window.owner.pid)
        card.setThumbnail(fallback)
        guard let cgID = window.cgID, cgID != 0 else { return }
        let warm = ThumbnailCache.shared.cachedThumbnail(for: cgID, targetSize: targetSize)
        if let warm { card.setThumbnail(warm) }
        // A warm-but-stale entry still gets an async refresh kicked off.
        guard warm == nil || !ThumbnailCache.shared.isWarmEntryFresh(for: cgID, targetSize: targetSize) else { return }
        let windowID = window.id
        Task { @MainActor [weak self, weak card] in
            let image = await ThumbnailCache.shared.thumbnail(
                for: window,
                targetSize: targetSize,
                scale: scale
            )
            guard let self, let card, self.cards[windowID] === card else { return }
            card.setThumbnail(image)
        }
    }

    private func activate(window: WindowDescriptor) {
        Task { @MainActor in
            _ = await WindowEngine.shared.executeCommand(.focus(window.id))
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
        // Respect the overflow grid guard (>10 cards scroll the NSScrollView instead of minimizing).
        guard isVisible, !currentWindows.isEmpty, currentWindows.count <= 10 else { return }
        var targetID = hoveredWindowID
        if targetID == nil, let frame = panelFrameQuartz, frame.contains(location),
           let contentView,
           let card = contentView.card(at: contentPoint(for: location, panelFrame: frame)) {
            targetID = card.descriptor.id
        }
        guard let targetID else { return }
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
        panel.setFrame(appKitRect, display: false)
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
        guard isVisible, hideTimer == nil else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: hideGraceSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.fireHideCheck() }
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
        layer?.cornerRadius = 18
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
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
            let documentPoint = documentView.convert(clipPoint, from: clipView)
            return cards.first { $0.frame.insetBy(dx: -6, dy: -6).contains(documentPoint) }
        }
        return cards.first { $0.frame.insetBy(dx: -6, dy: -6).contains(point) }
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

    private let thumbnailView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let minimizedBadge = NSView()
    private let minimizedBadgeLabel = NSTextField(labelWithString: "–")
    private let closeButton = NSButton(title: "×", target: nil, action: nil)
    private var isHovered = false
    /// When false (overflowing grid), scroll-wheel events pass through to the NSScrollView.
    var scrollMinimizeEnabled = true

    init(frame frameRect: NSRect, window: WindowDescriptor) {
        self.descriptor = window
        self.isMinimized = window.state.isMinimized
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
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
    /// hits on them are re-targeted to the card, while the `×` button keeps its target.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === closeButton || hit === self { return hit }
        return self
    }

    private func configureSubviews() {
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.imageAlignment = .alignCenter
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 8
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        addSubview(thumbnailView)

        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.stringValue = descriptor.title?.isEmpty == false ? descriptor.title! : descriptor.owner.bundleID
        addSubview(titleLabel)

        minimizedBadge.wantsLayer = true
        minimizedBadge.layer?.cornerRadius = 5
        minimizedBadge.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.92).cgColor
        minimizedBadgeLabel.font = .systemFont(ofSize: 9, weight: .bold)
        minimizedBadgeLabel.textColor = .white
        minimizedBadgeLabel.alignment = .center
        minimizedBadge.addSubview(minimizedBadgeLabel)
        addSubview(minimizedBadge)

        closeButton.isBordered = false
        closeButton.bezelStyle = .inline
        closeButton.font = .systemFont(ofSize: 13, weight: .bold)
        closeButton.contentTintColor = .white
        closeButton.wantsLayer = true
        closeButton.layer?.cornerRadius = 9
        closeButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        closeButton.target = self
        closeButton.action = #selector(closeButtonClicked)
        addSubview(closeButton)
    }

    override func layout() {
        super.layout()
        thumbnailView.frame = CGRect(x: 8, y: 8, width: bounds.width - 16, height: 62)
        titleLabel.frame = CGRect(x: 8, y: 74, width: bounds.width - 16, height: 16)
        minimizedBadge.frame = CGRect(x: 8, y: 96, width: 10, height: 10)
        minimizedBadgeLabel.frame = minimizedBadge.bounds
        closeButton.frame = CGRect(x: bounds.width - 32, y: 8, width: 24, height: 24)
    }

    func setThumbnail(_ image: NSImage?) {
        thumbnailView.image = image
    }

    func setMinimized(_ minimized: Bool) {
        isMinimized = minimized
        minimizedBadge.isHidden = !minimized
        titleLabel.alphaValue = minimized ? 0.55 : 1
    }

    private func updateAppearance() {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(isHovered ? 0.16 : 0.08).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = (isHovered ? NSColor.white.withAlphaComponent(0.35) : NSColor.white.withAlphaComponent(0.10)).cgColor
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
        onActivate?(descriptor)
    }

    override func scrollWheel(with event: NSEvent) {
        guard scrollMinimizeEnabled else {
            super.scrollWheel(with: event)
            return
        }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 20
        onScroll?(descriptor, event.scrollingDeltaY * scale)
    }

    @objc private func closeButtonClicked() {
        onClose?(descriptor)
    }
}

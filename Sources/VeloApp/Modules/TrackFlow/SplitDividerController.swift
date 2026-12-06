import Cocoa
import VeloCore

/// Visual kind of the floating divider handle.
enum SplitHandleKind {
    case none
    case vertical    // .resizeLeftRight pill
    case horizontal  // .resizeUpDown pill
    case cross       // .crosshair 4-way intersection handle
}

/// Detects live tiled seams under the pointer and floats a translucent drag handle.
/// Dragging resizes ALL adjacent windows (2-way or 4-way) live; double-click swaps a pair.
@MainActor
public final class SplitDividerController {
    public static let shared = SplitDividerController()

    private static let hoverTolerance: CGFloat = 12
    private static let intersectionTolerance: CGFloat = 14
    private static let refreshInterval: TimeInterval = 0.1   // ~10Hz seam refresh
    private static let dragApplyInterval: TimeInterval = 1.0 / 30.0
    private static let doubleClickInterval: TimeInterval = 0.4

    private let panel: NSPanel
    private let handleView = SplitDividerHandleView()

    // Seam cache (refreshed ~10Hz while the pointer moves and no window is being dragged).
    private var seams: [TileSeam] = []
    private var seamWindows: [WindowDescriptor] = []
    private var hoveredSeamID: String?
    private var lastRefresh: TimeInterval = 0
    private var refreshInFlight = false

    // Live drag state.
    private var dragSeam: TileSeam?
    private var dragWindows: [WindowDescriptor] = []
    private var dragStart: CGPoint = .zero
    private var dragPointer: CGPoint = .zero
    private var didDragMove = false
    private var lastDragApply: TimeInterval = 0
    private var handleSeam: TileSeam?

    // Live AX writes are single-flight; only the newest plan stays pending.
    private var liveResizeInFlight = false
    private var pendingLivePlan: PlacementPlan?
    private var pendingCommitPlan: PlacementPlan?

    // Double-click swap state.
    private var lastClickTime: TimeInterval = 0
    private var lastClickSeamID: String?
    private var activeCursorKind: SplitHandleKind?

    private init() {
        panel = OverlayPanelFactory.makeBorderlessPanel()
        panel.setContentSize(NSSize(width: 10, height: 10))
        panel.contentView = handleView
    }

    // MARK: - Public API

    public func handleIntent(_ intent: TapIntent) {
        switch intent {
        case .splitDividerMouseDown(let location, _, _):
            handleMouseDown(at: location)
        case .splitDividerMouseUp(let location, let didMove, _, _):
            handleMouseUp(at: location, tapDidMove: didMove)
        case .tapDisabledReset:
            hide()
        default:
            break
        }
    }

    public func handleMotion(_ motion: CoalescedMotion) {
        guard SettingsStore.shared.config.splitDividerEnabled else {
            if panel.isVisible || hoveredSeamID != nil || handleSeam != nil { hide() }
            return
        }

        // Our own divider drag takes priority, but only for motions the tap router
        // explicitly marked as split-divider drags.
        if let seam = dragSeam {
            guard motion.isSplitDividerDragging else { return }
            dragPointer = motion.location
            if hypot(motion.location.x - dragStart.x, motion.location.y - dragStart.y) > 2 {
                didDragMove = true
            }
            if didDragMove {
                throttledDragApply()
                presentHandle(for: seam, at: motion.location)
            }
            return
        }

        // If a split-divider drag motion arrives before mouseDown is processed, keep cached seam intact.
        if motion.isSplitDividerDragging {
            return
        }

        // While a regular window is being dragged, cached seams are stale — hide the handle.
        guard !motion.isDragging else {
            if panel.isVisible || hoveredSeamID != nil || handleSeam != nil { hide() }
            return
        }

        refreshSeamsIfNeeded(at: motion.location)

        let hit = seamHit(at: motion.location)
        hoveredSeamID = hit?.id
        presentHandle(for: hit, at: motion.location)
    }

    public func hide() {
        dragSeam = nil
        dragWindows = []
        didDragMove = false
        seams = []
        seamWindows = []
        hoveredSeamID = nil
        handleSeam = nil
        pendingLivePlan = nil
        panel.orderOut(nil)
        AppCoordinator.shared.setSplitDividerHotRect(.zero)
        updateCursor(for: .none)
    }

    // MARK: - Mouse handling

    private func handleMouseDown(at point: CGPoint) {
        guard SettingsStore.shared.config.splitDividerEnabled,
              let seam = seamForVisibleHandle(at: point) else { return }
        dragSeam = seam
        dragWindows = seamWindows
        dragStart = point
        dragPointer = point
        didDragMove = false
        lastDragApply = 0
        hoveredSeamID = seam.id
    }

    /// The tap router only emits `.splitDividerMouseDown` inside the published handle
    /// hot-rect, so prefer the seam that owns the visible handle over a fresh hit-test.
    private func seamForVisibleHandle(at point: CGPoint) -> TileSeam? {
        if let handleSeam {
            if let fresh = seams.first(where: { $0.id == handleSeam.id }) {
                return fresh
            }
            return handleSeam
        }
        return seamHit(at: point)
    }

    private func handleMouseUp(at point: CGPoint, tapDidMove: Bool) {
        guard let seam = dragSeam else { return }
        let windows = dragWindows
        let start = dragStart
        let releaseDistance = hypot(point.x - start.x, point.y - start.y)
        let wasDragging = tapDidMove || didDragMove || releaseDistance > 2
        dragSeam = nil
        dragWindows = []
        didDragMove = false

        if wasDragging {
            commitDrag(seam: seam, windows: windows, start: start, to: point)
        } else {
            handleDividerClick(seam: seam)
        }
        // Windows just moved — force a seam refresh on the next motion tick.
        lastRefresh = 0
        refreshSeamsIfNeeded(at: point)
    }

    /// Double-click on a 2-window divider swaps the adjacent windows.
    private func handleDividerClick(seam: TileSeam) {
        let now = ProcessInfo.processInfo.systemUptime
        let isDoubleClick = now - lastClickTime <= Self.doubleClickInterval && lastClickSeamID == seam.id
        lastClickTime = now
        lastClickSeamID = seam.id

        guard isDoubleClick,
              seam.quadWindows.isEmpty,
              seam.leftOrTopWindows.count + seam.rightOrBottomWindows.count == 2 else { return }
        let ids = seam.leftOrTopWindows + seam.rightOrBottomWindows
        guard let a = seamWindows.first(where: { $0.id == ids[0] }),
              let b = seamWindows.first(where: { $0.id == ids[1] }),
              let plan = SnapPlanner.planSwap(a, b, displays: DisplayCache.shared.snapshot) else { return }
        Task { _ = await WindowEngine.shared.commit(plan: plan) }
    }

    // MARK: - Seam refresh (~10Hz)

    private func refreshSeamsIfNeeded(at point: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastRefresh >= Self.refreshInterval, !refreshInFlight else { return }
        lastRefresh = now
        refreshInFlight = true

        let snap = DisplayCache.shared.snapshot
        let gap = CGFloat(SettingsStore.shared.config.snapMargin)
        Task { @MainActor in
            defer { self.refreshInFlight = false }
            guard let display = snap.display(containing: point) ?? snap.primary else {
                self.seams = []
                self.seamWindows = []
                return
            }
            let windows = await AXExecutor.shared.run {
                WindowIndex.shared.visibleWindows(displays: snap)
            }
            guard !Task.isCancelled, self.dragSeam == nil else { return }
            let onDisplay = windows.filter { $0.displayID == display.id }
            self.seams = SnapPlanner.detectSeams(on: display, windows: onDisplay, gap: gap)
            self.seamWindows = onDisplay
        }
    }

    // MARK: - Hit testing (Quartz points)

    private func seamHit(at point: CGPoint) -> TileSeam? {
        // 4-way center intersections win under the cursor.
        for seam in seams {
            guard case .intersection(let center) = seam.kind else { continue }
            if hypot(point.x - center.x, point.y - center.y) <= Self.intersectionTolerance,
               !isSeamOccluded(seam, at: point) {
                return seam
            }
        }
        var best: TileSeam?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for seam in seams {
            switch seam.kind {
            case .vertical(let x, let yRange):
                guard abs(point.x - x) <= Self.hoverTolerance,
                      point.y >= yRange.lowerBound - Self.hoverTolerance,
                      point.y <= yRange.upperBound + Self.hoverTolerance,
                      !isSeamOccluded(seam, at: point) else { continue }
                let d = abs(point.x - x)
                if d < bestDist { bestDist = d; best = seam }
            case .horizontal(let y, let xRange):
                guard abs(point.y - y) <= Self.hoverTolerance,
                      point.x >= xRange.lowerBound - Self.hoverTolerance,
                      point.x <= xRange.upperBound + Self.hoverTolerance,
                      !isSeamOccluded(seam, at: point) else { continue }
                let d = abs(point.y - y)
                if d < bestDist { bestDist = d; best = seam }
            case .intersection:
                continue
            }
        }
        return best
    }

    /// `seamWindows` preserves `WindowIndex.visibleWindows` front-to-back order: the first
    /// window containing `point` is topmost. Reject the seam when that window is uninvolved.
    private func isSeamOccluded(_ seam: TileSeam, at point: CGPoint) -> Bool {
        let involved = Set(seam.leftOrTopWindows + seam.rightOrBottomWindows + seam.quadWindows)
        for window in seamWindows {
            guard let frame = window.frame, frame.contains(point) else { continue }
            return !involved.contains(window.id)
        }
        return false
    }

    // MARK: - Handle presentation

    private func presentHandle(for seam: TileSeam?, at point: CGPoint) {
        guard let seam else {
            if panel.isVisible || hoveredSeamID != nil || handleSeam != nil { hide() }
            return
        }
        let kind: SplitHandleKind = switch seam.kind {
        case .vertical: .vertical
        case .horizontal: .horizontal
        case .intersection: .cross
        }
        if handleView.kind != kind {
            handleView.kind = kind
            resizeHandlePanel(for: kind)
        }
        placePanel(atQuartz: handleAnchor(for: seam, pointer: point))
        handleSeam = seam
        publishHotRect(for: seam)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        updateCursor(for: kind)
    }

    /// Publish the seam's Quartz hit rect (6pt inflated) for exclusive tap ownership.
    private func publishHotRect(for seam: TileSeam) {
        let reach = Self.hoverTolerance + 6
        let rect: CGRect = switch seam.kind {
        case .vertical(let x, let yRange):
            CGRect(
                x: x - reach,
                y: yRange.lowerBound - reach,
                width: reach * 2,
                height: (yRange.upperBound - yRange.lowerBound) + reach * 2
            )
        case .horizontal(let y, let xRange):
            CGRect(
                x: xRange.lowerBound - reach,
                y: y - reach,
                width: (xRange.upperBound - xRange.lowerBound) + reach * 2,
                height: reach * 2
            )
        case .intersection(let center):
            CGRect(
                x: center.x - Self.intersectionTolerance - 6,
                y: center.y - Self.intersectionTolerance - 6,
                width: (Self.intersectionTolerance + 6) * 2,
                height: (Self.intersectionTolerance + 6) * 2
            )
        }
        AppCoordinator.shared.setSplitDividerHotRect(rect)
    }

    /// Anchor point on the seam, clamped so the handle stays inside the seam's active range.
    private func handleAnchor(for seam: TileSeam, pointer: CGPoint) -> CGPoint {
        switch seam.kind {
        case .vertical(let x, let yRange):
            return CGPoint(
                x: x,
                y: min(max(pointer.y, yRange.lowerBound + 12), yRange.upperBound - 12)
            )
        case .horizontal(let y, let xRange):
            return CGPoint(
                x: min(max(pointer.x, xRange.lowerBound + 12), xRange.upperBound - 12),
                y: y
            )
        case .intersection(let center):
            return center
        }
    }

    private func resizeHandlePanel(for kind: SplitHandleKind) {
        let size: NSSize = switch kind {
        case .vertical: NSSize(width: 10, height: 84)
        case .horizontal: NSSize(width: 84, height: 10)
        case .cross: NSSize(width: 34, height: 34)
        case .none: NSSize(width: 10, height: 10)
        }
        if panel.frame.size != size {
            panel.setContentSize(size)
        }
    }

    private func placePanel(atQuartz point: CGPoint) {
        let flipY = DisplayCache.shared.snapshot.appKitFlipY
        let p = ScreenGeometry.quartzToAppKit(point, appKitFlipY: flipY)
        let size = panel.frame.size
        panel.setFrameOrigin(CGPoint(
            x: (p.x - size.width / 2).rounded(),
            y: (p.y - size.height / 2).rounded()
        ))
    }

    // MARK: - Cursor

    private func updateCursor(for kind: SplitHandleKind) {
        let cursor: NSCursor? = switch kind {
        case .vertical: .resizeLeftRight
        case .horizontal: .resizeUpDown
        case .cross: .crosshair
        case .none: nil
        }
        if let cursor {
            guard activeCursorKind != kind else { return }
            activeCursorKind = kind
            cursor.set()
        } else if activeCursorKind != nil {
            activeCursorKind = nil
            // Restore the arrow; the app under the pointer resets it on next tracking anyway.
            NSCursor.arrow.set()
        }
    }

    // MARK: - Drag resize

    private func throttledDragApply() {
        guard let seam = dragSeam else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDragApply >= Self.dragApplyInterval else { return }
        lastDragApply = now
        applySeamResize(
            seam: seam,
            windows: dragWindows,
            start: dragStart,
            pointer: dragPointer,
            recordHistory: false
        )
    }

    /// Final commit on mouse-up (records pre-drag history via `WindowEngine.commit`).
    private func commitDrag(seam: TileSeam, windows: [WindowDescriptor], start: CGPoint, to point: CGPoint) {
        applySeamResize(seam: seam, windows: windows, start: start, pointer: point, recordHistory: true)
    }

    private func applySeamResize(
        seam: TileSeam,
        windows: [WindowDescriptor],
        start: CGPoint,
        pointer: CGPoint,
        recordHistory: Bool
    ) {
        let delta = CGVector(dx: pointer.x - start.x, dy: pointer.y - start.y)
        let gap = CGFloat(SettingsStore.shared.config.snapMargin)
        guard let plan = SnapPlanner.planSeamResize(
            seam: seam,
            delta: delta,
            windows: windows,
            displays: DisplayCache.shared.snapshot,
            gap: gap
        ) else { return }

        if recordHistory {
            pendingLivePlan = nil
            if liveResizeInFlight {
                pendingCommitPlan = plan
            } else {
                pendingCommitPlan = nil
                Task { _ = await WindowEngine.shared.commit(plan: plan) }
            }
        } else {
            // Live drag: raw AX writes off-main, no history/verification commit.
            enqueueLiveResize(plan)
        }
    }

    /// Single-flight live AX resize: at most one write in flight plus one newest pending plan,
    /// so a slow app can never accumulate a backlog ahead of the mouse-up commit.
    private func enqueueLiveResize(_ plan: PlacementPlan) {
        if liveResizeInFlight {
            pendingLivePlan = plan
            return
        }
        liveResizeInFlight = true
        Task { @MainActor in
            _ = await AXExecutor.shared.applyAsync(plan: plan)
            self.liveResizeInFlight = false
            if let pending = self.pendingLivePlan {
                self.pendingLivePlan = nil
                self.enqueueLiveResize(pending)
            } else if let commitPlan = self.pendingCommitPlan {
                self.pendingCommitPlan = nil
                _ = await WindowEngine.shared.commit(plan: commitPlan)
            }
        }
    }
}

// MARK: - Handle view

/// Draws the translucent pill / cross handle inside the borderless panel.
private final class SplitDividerHandleView: NSView {
    var kind: SplitHandleKind = .none {
        didSet { if kind != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        switch kind {
        case .vertical, .horizontal:
            drawPill()
        case .cross:
            drawCross()
        case .none:
            break
        }
    }

    private func drawPill() {
        let rect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        NSColor.white.withAlphaComponent(0.16).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 1
        path.stroke()

        // Accent drag-axis indicator.
        TrackFlowChrome.accentColor.setFill()
        let bar: NSRect = kind == .vertical
            ? NSRect(x: bounds.midX - 1, y: bounds.minY + 12, width: 2, height: bounds.height - 24)
            : NSRect(x: bounds.minX + 12, y: bounds.midY - 1, width: bounds.width - 24, height: 2)
        NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
    }

    private func drawCross() {
        let circleRect = bounds.insetBy(dx: 3, dy: 3)
        let circle = NSBezierPath(ovalIn: circleRect)
        NSColor.white.withAlphaComponent(0.16).setFill()
        circle.fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()
        circle.lineWidth = 1
        circle.stroke()

        TrackFlowChrome.accentColor.setFill()
        let armV = NSRect(x: bounds.midX - 1, y: circleRect.minY + 4, width: 2, height: circleRect.height - 8)
        let armH = NSRect(x: circleRect.minX + 4, y: bounds.midY - 1, width: circleRect.width - 8, height: 2)
        NSBezierPath(roundedRect: armV, xRadius: 1, yRadius: 1).fill()
        NSBezierPath(roundedRect: armH, xRadius: 1, yRadius: 1).fill()
    }
}

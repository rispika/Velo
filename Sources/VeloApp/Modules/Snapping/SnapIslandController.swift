import Cocoa
import VeloCore

/// 3x3 snap micro-grid. Row 0 is the TOP row (Quartz convention); y grows upward in AppKit view coords.
private final class GridSelectorView: NSView {
    var cellSize: CGFloat = 32
    var cellGap: CGFloat = 5
    var accentColor: NSColor = .systemBlue

    private var cellLayers: [CAShapeLayer] = []

    var pitch: CGFloat { cellSize + cellGap }
    var totalSize: CGSize { CGSize(width: 3 * pitch - cellGap, height: 3 * pitch - cellGap) }

    override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for _ in 0..<9 {
            let layer = CAShapeLayer()
            layer.fillColor = NSColor.white.withAlphaComponent(0.10).cgColor
            layer.strokeColor = NSColor.white.withAlphaComponent(0.14).cgColor
            layer.lineWidth = 0.5
            layer.cornerRadius = 6
            self.layer?.addSublayer(layer)
            cellLayers.append(layer)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// Map a view-local point to a (column, row) cell; row 0 = top.
    func cellIndex(at point: CGPoint) -> (col: Int, row: Int)? {
        guard bounds.contains(point) else { return nil }
        let col = min(2, max(0, Int(point.x / pitch)))
        let rowFromBottom = min(2, max(0, Int(point.y / pitch)))
        return (col, 2 - rowFromBottom)
    }

    func setHover(columns: ClosedRange<Int>, rows: ClosedRange<Int>) {
        for (i, cellLayer) in cellLayers.enumerated() {
            let row = i / 3
            let col = i % 3
            let inside = columns.contains(col) && rows.contains(row)
            cellLayer.fillColor = (inside
                ? accentColor.withAlphaComponent(0.85)
                : NSColor.white.withAlphaComponent(0.10)
            ).cgColor
        }
    }

    func clearHover() {
        for cellLayer in cellLayers {
            cellLayer.fillColor = NSColor.white.withAlphaComponent(0.10).cgColor
        }
    }

    override func layout() {
        super.layout()
        for (i, cellLayer) in cellLayers.enumerated() {
            let row = i / 3   // row 0 = top
            let col = i % 3
            cellLayer.frame = CGRect(
                x: CGFloat(col) * pitch,
                y: CGFloat(2 - row) * pitch,
                width: cellSize,
                height: cellSize
            )
        }
    }
}

/// Floating glassmorphic Snap Island anchored notch-safely near `DisplayInfo.islandAnchorRect`.
/// Selection is driven entirely by `updatePointer` (the panel ignores mouse events because
/// the left button is held by the window being dragged).
@MainActor
public final class SnapIslandController {
    public static let shared = SnapIslandController()

    private var panel: NSPanel?
    private var container: GlassPanelContainerView?
    private var gridView: GridSelectorView?
    private var gridFrame: CGRect = .zero
    private var presetRegions: [(rect: CGRect, button: NSButton, action: SnapAction)] = []
    private var buttonActions: [(button: NSButton, action: SnapAction)] = []

    private var display: DisplayInfo?
    private var hoveredButton: NSButton?
    private var hoverAction: SnapAction?
    private var pointerInGrid = false
    private var gridAnchor: (col: Int, row: Int)?
    private var didShowOverlay = false
    private var panelContentSize: CGSize = .zero

    public var isVisible: Bool { panel?.isVisible ?? false }
    public var selectedAction: SnapAction? { hoverAction }

    /// Current panel frame converted back to Quartz global coordinates for corridor hit-testing.
    public var panelFrameQuartz: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        return ScreenGeometry.appKitToQuartz(
            panel.frame,
            appKitFlipY: DisplayCache.shared.snapshot.appKitFlipY
        )
    }

    private var accentColor: NSColor {
        NSColor(hexString: SettingsStore.shared.config.accentHex) ?? .systemBlue
    }

    private init() {}

    /// Show (or refresh) the island on `display` with live vacant-slot suggestions.
    public func show(on display: DisplayInfo, vacantSlots: [VacantSlot]) {
        self.display = display
        ensurePanel()
        rebuildContent(vacantSlots: vacantSlots.filter { $0.displayID == display.id })
        positionPanel(on: display)
        clearHover()

        guard let panel, !panel.isVisible else { return }
        panel.alphaValue = 0
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.panel?.animator().alphaValue = 1
        }
    }

    /// Feed the current Quartz pointer position; highlights hovered preset/grid cell
    /// and drives `FootprintOverlay` with the resolved preview frame.
    public func updatePointer(quartzPoint: CGPoint, targetWindow: WindowDescriptor) {
        guard isVisible, let panel, display != nil else { return }
        let flip = DisplayCache.shared.snapshot.appKitFlipY
        let appKitPoint = ScreenGeometry.quartzToAppKit(quartzPoint, appKitFlipY: flip)
        let local = CGPoint(
            x: appKitPoint.x - panel.frame.minX,
            y: appKitPoint.y - panel.frame.minY
        )

        for region in presetRegions where region.rect.contains(local) {
            setHoveredButton(region.button)
            clearGridHover()
            applyPreview(action: region.action, target: targetWindow)
            return
        }

        if gridFrame.contains(local), let grid = gridView {
            let cell = grid.cellIndex(at: CGPoint(
                x: local.x - gridFrame.minX,
                y: local.y - gridFrame.minY
            ))
            updateGridHover(cell: cell, target: targetWindow)
            return
        }

        clearHover()
    }

    public func hide() {
        clearHover()
        panel?.orderOut(nil)
        panel?.alphaValue = 1
        display = nil
    }

    // MARK: - Panel construction

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = OverlayPanelFactory.makeBorderlessPanel(
            collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        )
        p.setContentSize(NSSize(width: 400, height: 160))

        let c = GlassPanelContainerView(frame: .zero)
        c.cornerRadius = 14
        c.chromeFillColor = NSColor.white.withAlphaComponent(0.05)
        c.chromeBorderColor = NSColor.white.withAlphaComponent(0.16)
        c.chromeBorderWidth = 0.5
        p.contentView = c
        panel = p
        container = c
    }

    private static let presetLayouts: [LayoutID] = [
        .leftHalf, .rightHalf,
        .firstThird, .centerThird, .lastThird,
        .firstTwoThirds, .lastTwoThirds,
        .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
        .maximize,
    ]

    private func rebuildContent(vacantSlots: [VacantSlot]) {
        guard let host = container?.effectView, let display else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        presetRegions.removeAll()
        buttonActions.removeAll()

        var items: [(SnapAction, String)] = Self.presetLayouts.map {
            (.layout($0, allowCycle: false), $0.displayName)
        }
        for slot in vacantSlots {
            items.append((.fillVacant(slot), slot.label))
        }

        let presetRow = NSStackView()
        presetRow.orientation = .horizontal
        presetRow.spacing = 4
        presetRow.alignment = .centerY
        presetRow.translatesAutoresizingMaskIntoConstraints = false
        for (action, title) in items {
            let button = NSButton(title: title, target: nil, action: nil)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11, weight: .medium)
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            presetRow.addArrangedSubview(button)
            buttonActions.append((button, action))
        }

        let grid = GridSelectorView()
        grid.accentColor = accentColor
        grid.translatesAutoresizingMaskIntoConstraints = false
        let gridSize = grid.totalSize
        NSLayoutConstraint.activate([
            grid.widthAnchor.constraint(equalToConstant: gridSize.width),
            grid.heightAnchor.constraint(equalToConstant: gridSize.height),
        ])
        gridView = grid

        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 10
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(presetRow)
        column.addArrangedSubview(grid)

        let fit = column.fittingSize
        let maxWidth = max(280, display.workArea.width - 32)
        let maxHeight = max(140, display.workArea.height - 32)
        let contentSize = CGSize(
            width: min(fit.width + 28, maxWidth),
            height: min(fit.height + 24, maxHeight)
        )
        panelContentSize = contentSize
        panel?.setContentSize(contentSize)

        host.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -14),
            column.topAnchor.constraint(equalTo: host.topAnchor, constant: 12),
            column.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -12),
        ])
        host.layoutSubtreeIfNeeded()

        for (button, action) in buttonActions {
            let rect = button.convert(button.bounds, to: container)
            presetRegions.append((rect, button, action))
        }
        gridFrame = grid.convert(grid.bounds, to: container)
    }

    /// Anchor the panel just below the notch/menu-bar safe line, horizontally centered,
    /// clamped inside the display work area.
    private func positionPanel(on display: DisplayInfo) {
        guard let panel else { return }
        let flip = DisplayCache.shared.snapshot.appKitFlipY
        let anchorAK = ScreenGeometry.quartzToAppKit(display.islandAnchorRect, appKitFlipY: flip)
        let workAK = ScreenGeometry.quartzToAppKit(display.workArea, appKitFlipY: flip)
        let size = panelContentSize

        let x = ScreenGeometry.clamp(
            anchorAK.midX - size.width / 2,
            min: workAK.minX + 8,
            max: workAK.maxX - size.width - 8
        )
        let y = ScreenGeometry.clamp(
            anchorAK.maxY - size.height,
            min: workAK.minY + 8,
            max: workAK.maxY - size.height - 8
        )
        panel.setFrame(CGRect(x: x, y: y, width: size.width, height: size.height), display: false)
    }

    // MARK: - Hover / preview

    private func applyPreview(action: SnapAction, target: WindowDescriptor) {
        hoverAction = action
        guard let display,
              let plan = WindowEngine.shared.previewPlan(
                  action: action,
                  target: target,
                  preferredDisplayID: display.id
              ),
              let placement = plan.primaryPlacement else {
            FootprintOverlay.shared.hide()
            didShowOverlay = false
            return
        }
        FootprintOverlay.shared.show(quartzFrame: placement.targetFrame, animated: true)
        didShowOverlay = true
    }

    private func updateGridHover(cell: (col: Int, row: Int)?, target: WindowDescriptor) {
        guard let cell, let grid = gridView, display != nil else {
            clearHover()
            return
        }
        setHoveredButton(nil)
        if !pointerInGrid {
            pointerInGrid = true
            gridAnchor = cell
        }
        let anchor = gridAnchor ?? cell
        let cols = min(anchor.col, cell.col)...max(anchor.col, cell.col)
        let rows = min(anchor.row, cell.row)...max(anchor.row, cell.row)
        grid.setHover(columns: cols, rows: rows)
        let norm = NormalizedRect.gridSpan(columns: 3, rows: 3, colRange: cols, rowRange: rows)
        applyPreview(action: .custom(norm), target: target)
    }

    private func setHoveredButton(_ button: NSButton?) {
        guard hoveredButton !== button else { return }
        hoveredButton?.bezelColor = nil
        hoveredButton = button
        button?.bezelColor = accentColor
    }

    private func clearGridHover() {
        pointerInGrid = false
        gridAnchor = nil
        gridView?.clearHover()
    }

    private func clearHover() {
        setHoveredButton(nil)
        clearGridHover()
        hoverAction = nil
        if didShowOverlay {
            FootprintOverlay.shared.hide()
            didShowOverlay = false
        }
    }
}

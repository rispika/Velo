import Cocoa
import VeloCore

private final class SnapIslandCardsView: NSView {
    private let model: SnapIslandModel
    private let cardLayers: [CAShapeLayer]
    private let zoneLayers: [[CAShapeLayer]]

    override var isFlipped: Bool { true }

    private var layoutScale: CGFloat {
        min(bounds.width / model.bounds.width, bounds.height / model.bounds.height)
    }

    init(model: SnapIslandModel) {
        self.model = model
        cardLayers = model.cards.map { _ in CAShapeLayer() }
        zoneLayers = model.cards.map { card in card.zones.map { _ in CAShapeLayer() } }
        super.init(frame: model.bounds)
        wantsLayer = true
        for (bezel, tiles) in zip(cardLayers, zoneLayers) {
            layer?.addSublayer(bezel)
            tiles.forEach { layer?.addSublayer($0) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func zone(atWindowPoint point: CGPoint) -> SnapIslandModel.Zone? {
        guard layoutScale > 0 else { return nil }
        let local = convert(point, from: nil)
        return model.hitTest(panelPoint: CGPoint(x: local.x / layoutScale, y: local.y / layoutScale))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardLayers.forEach { $0.contentsScale = scale }
        for tiles in zoneLayers {
            tiles.forEach { $0.contentsScale = scale }
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let scale = layoutScale
        var transform = CGAffineTransform(scaleX: scale, y: scale)
        let radius = SnapIslandModel.cardCornerRadius

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, card) in model.cards.enumerated() {
            let bezel = cardLayers[index]
            bezel.frame = bounds
            bezel.path = CGPath(
                roundedRect: card.frame, cornerWidth: radius, cornerHeight: radius, transform: &transform
            )
            for (zone, tile) in zip(card.zones, zoneLayers[index]) {
                tile.frame = bounds
                tile.path = Self.tilePath(for: zone).copy(using: &transform)
            }
        }
        CATransaction.commit()
    }

    func setHover(_ hovered: LayoutID?, accent: NSColor, animated: Bool) {
        let accentBorder = accent.blended(withFraction: 0.35, of: .white) ?? accent

        CATransaction.begin()
        CATransaction.setDisableActions(!animated || !SettingsStore.shared.config.animateSnaps)
        CATransaction.setAnimationDuration(0.09)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        for (index, card) in model.cards.enumerated() {
            let active = card.zones.contains { $0.layout == hovered }
            let bezel = cardLayers[index]
            bezel.fillColor = NSColor.white.withAlphaComponent(active ? 0.07 : 0.045).cgColor
            bezel.strokeColor = NSColor.white.withAlphaComponent(active ? 0.26 : 0.13).cgColor
            bezel.lineWidth = 0.75

            for (zone, tile) in zip(card.zones, zoneLayers[index]) {
                if zone.layout == hovered {
                    tile.fillColor = accent.withAlphaComponent(0.76).cgColor
                    tile.strokeColor = accentBorder.cgColor
                    tile.lineWidth = 1.25
                } else {
                    tile.fillColor = NSColor.white.withAlphaComponent(active ? 0.08 : 0.13).cgColor
                    tile.strokeColor = NSColor.white.withAlphaComponent(active ? 0.14 : 0.22).cgColor
                    tile.lineWidth = 0.75
                }
            }
        }
        CATransaction.commit()
    }

    private static func tilePath(for zone: SnapIslandModel.Zone) -> CGPath {
        let rect = zone.frame
        let radii = zone.cornerRadii
        let topLeft = CGPoint(x: rect.minX, y: rect.minY)
        let topRight = CGPoint(x: rect.maxX, y: rect.minY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)

        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + radii.topLeft, y: rect.minY))
        path.addArc(tangent1End: topRight, tangent2End: bottomRight, radius: radii.topRight)
        path.addArc(tangent1End: bottomRight, tangent2End: bottomLeft, radius: radii.bottomRight)
        path.addArc(tangent1End: bottomLeft, tangent2End: topLeft, radius: radii.bottomLeft)
        path.addArc(tangent1End: topLeft, tangent2End: topRight, radius: radii.topLeft)
        path.closeSubpath()
        return path
    }
}

/// Floating snap layouts driven by the dragged pointer. The panel itself ignores mouse events.
@MainActor
public final class SnapIslandController {
    public static let shared = SnapIslandController()

    private var preset = IslandPreset.standard
    private var model = SnapIslandModel()
    private var panel: NSPanel?
    private var cardsView: SnapIslandCardsView?
    private var hoveredLayout: LayoutID?
    private var previewFrame: CGRect?

    public private(set) var activeDisplayID: CGDirectDisplayID?

    public var selectedAction: SnapAction? {
        hoveredLayout.map { .layout($0, allowCycle: false) }
    }

    public var panelFrameQuartz: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        return ScreenGeometry.appKitToQuartz(
            panel.frame, appKitFlipY: DisplayCache.shared.snapshot.appKitFlipY
        )
    }

    private var accentColor: NSColor {
        NSColor(hexString: SettingsStore.shared.config.accentHex) ?? .systemBlue
    }

    private init() {}

    public func show(on display: DisplayInfo) {
        let requested = SettingsStore.shared.config.power.island
        if requested != preset {
            hide()
            panel = nil
            cardsView = nil
            preset = requested
            model = SnapIslandModel(preset: requested)
        }
        if panel?.isVisible == true, activeDisplayID == display.id { return }

        let work = display.workArea
        let available = work.insetBy(dx: min(8, work.width / 4), dy: min(8, work.height / 4))
        let top = max(available.minY, display.islandAnchorRect.minY)
        let scale = min(1, available.width / model.bounds.width, (available.maxY - top) / model.bounds.height)
        guard scale > 0 else { return }

        let width = model.bounds.width * scale
        let x = ScreenGeometry.clamp(
            display.islandAnchorRect.midX - width / 2, min: available.minX, max: available.maxX - width
        )
        let frame = CGRect(x: x, y: top, width: width, height: model.bounds.height * scale)

        let panel = ensurePanel()
        clearHover(animated: false)
        activeDisplayID = display.id
        panel.setFrame(
            ScreenGeometry.quartzToAppKit(frame, appKitFlipY: DisplayCache.shared.snapshot.appKitFlipY),
            display: false
        )

        guard !panel.isVisible else { return }
        guard SettingsStore.shared.config.animateSnaps else {
            panel.alphaValue = 1
            panel.orderFront(nil)
            return
        }
        panel.alphaValue = 0
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    public func updatePointer(quartzPoint: CGPoint, targetWindow: WindowDescriptor, inTopBand: Bool) {
        guard let panel, panel.isVisible, let cardsView, let displayID = activeDisplayID else { return }
        let screenPoint = ScreenGeometry.quartzToAppKit(
            quartzPoint, appKitFlipY: DisplayCache.shared.snapshot.appKitFlipY
        )
        let windowPoint = panel.convertPoint(fromScreen: screenPoint)
        let zone = cardsView.zone(atWindowPoint: windowPoint)
        guard let layout = SnapIslandModel.selection(zone: zone, inTopBand: inTopBand) else {
            clearHover(animated: true)
            return
        }

        if hoveredLayout != layout {
            hoveredLayout = layout
            cardsView.setHover(layout, accent: accentColor, animated: true)
            WindowEngine.shared.performHaptic(.alignment)
        }

        let frame = WindowEngine.shared.previewPlan(
            action: .layout(layout, allowCycle: false),
            target: targetWindow,
            preferredDisplayID: displayID
        )?.primaryPlacement?.targetFrame
        guard frame != previewFrame else { return }
        previewFrame = frame
        if let frame {
            FootprintOverlay.shared.show(quartzFrame: frame, animated: true)
        } else {
            FootprintOverlay.shared.hide()
        }
    }

    public func hide() {
        guard let panel, panel.isVisible else { return }
        clearHover(animated: false)
        panel.orderOut(nil)
        panel.alphaValue = 1
        activeDisplayID = nil
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        // Keep the selector above the footprint, even when the footprint is shown afterward.
        let panel = OverlayPanelFactory.makeBorderlessPanel(
            level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1),
            collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        )
        panel.hasShadow = true
        panel.setContentSize(model.bounds.size)

        let container = GlassPanelContainerView(frame: model.bounds)
        container.appearance = NSAppearance(named: .darkAqua)
        container.effectView.material = .hudWindow
        container.effectView.layer?.zPosition = -1
        container.cornerRadius = 18
        container.chromeFillColor = NSColor.black.withAlphaComponent(0.18)
        container.chromeBorderColor = NSColor.white.withAlphaComponent(0.18)
        container.chromeBorderWidth = 0.75
        panel.contentView = container

        let cardsView = SnapIslandCardsView(model: model)
        cardsView.autoresizingMask = [.width, .height]
        cardsView.layer?.zPosition = 1
        container.addSubview(cardsView)
        cardsView.setHover(nil, accent: accentColor, animated: false)

        self.panel = panel
        self.cardsView = cardsView
        return panel
    }

    private func clearHover(animated: Bool) {
        if hoveredLayout != nil {
            hoveredLayout = nil
            cardsView?.setHover(nil, accent: accentColor, animated: animated)
        }
        if previewFrame != nil {
            previewFrame = nil
            FootprintOverlay.shared.hide()
        }
    }
}

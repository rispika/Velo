import Cocoa
import VeloCore

// MARK: - Shared chrome helpers (internal to the VeloApp target)

enum TrackFlowChrome {
    /// Accent color parsed from `SettingsStore` (`#RRGGBB`).
    static var accentColor: NSColor {
        NSColor(hexString: SettingsStore.shared.config.accentHex) ?? .systemBlue
    }
}

// MARK: - HUD item model

/// Non-layout glyphs drawn inside a HUD card thumbnail.
private enum TrackFlowHUDGlyph {
    case minimize
    case displayPrevious
    case displayNext
    case vacant
}

/// One selectable tile inside the TrackFlow HUD card grid.
private struct TrackFlowHUDItem: Equatable {
    let selection: TrackFlowSelection
    let labelKey: String
    let layout: LayoutID?
    let glyph: TrackFlowHUDGlyph?

    init(_ selection: TrackFlowSelection, labelKey: String, layout: LayoutID) {
        self.selection = selection
        self.labelKey = labelKey
        self.layout = layout
        self.glyph = nil
    }

    init(_ selection: TrackFlowSelection, labelKey: String, glyph: TrackFlowHUDGlyph) {
        self.selection = selection
        self.labelKey = labelKey
        self.layout = nil
        self.glyph = glyph
    }
}

private enum TrackFlowHUDItems {
    /// Tier 1: Halves / Maximize / Minimize / Quarters.
    static let tier1: [TrackFlowHUDItem] = [
        .init(.layout(.leftHalf), labelKey: "hud.leftHalf", layout: .leftHalf),
        .init(.layout(.rightHalf), labelKey: "hud.rightHalf", layout: .rightHalf),
        .init(.layout(.maximize), labelKey: "layout.maximize", layout: .maximize),
        .init(.minimize, labelKey: "hud.minimize", glyph: .minimize),
        .init(.layout(.topLeftQuarter), labelKey: "hud.topLeft", layout: .topLeftQuarter),
        .init(.layout(.topRightQuarter), labelKey: "hud.topRight", layout: .topRightQuarter),
        .init(.layout(.bottomLeftQuarter), labelKey: "hud.bottomLeft", layout: .bottomLeftQuarter),
        .init(.layout(.bottomRightQuarter), labelKey: "hud.bottomRight", layout: .bottomRightQuarter),
    ]

    /// Tier 2: Two-Thirds / Thirds / Center.
    static let tier2: [TrackFlowHUDItem] = [
        .init(.layout(.firstTwoThirds), labelKey: "hud.leftTwoThirds", layout: .firstTwoThirds),
        .init(.layout(.lastTwoThirds), labelKey: "hud.rightTwoThirds", layout: .lastTwoThirds),
        .init(.layout(.centerHalf), labelKey: "hud.centerHalf", layout: .centerHalf),
        .init(.layout(.center), labelKey: "layout.center", layout: .center),
        .init(.layout(.firstThird), labelKey: "hud.leftThird", layout: .firstThird),
        .init(.layout(.lastThird), labelKey: "hud.rightThird", layout: .lastThird),
        .init(.layout(.topHalf), labelKey: "hud.topHalf", layout: .topHalf),
        .init(.layout(.bottomHalf), labelKey: "hud.bottomHalf", layout: .bottomHalf),
    ]

    /// Tier 3: Displays / Vacant slot / Sixths.
    static let tier3: [TrackFlowHUDItem] = [
        .init(.previousDisplay, labelKey: "hud.previousDisplay", glyph: .displayPrevious),
        .init(.nextDisplay, labelKey: "hud.nextDisplay", glyph: .displayNext),
        .init(.vacantSlot(index: 0), labelKey: "hud.vacant", glyph: .vacant),
        .init(.layout(.almostMaximize), labelKey: "hud.almostMaximize", layout: .almostMaximize),
        .init(.layout(.centerThird), labelKey: "hud.centerThird", layout: .centerThird),
        .init(.layout(.topLeftSixth), labelKey: "hud.topLeft", layout: .topLeftSixth),
        .init(.layout(.topRightSixth), labelKey: "hud.topRight", layout: .topRightSixth),
        .init(.layout(.bottomLeftSixth), labelKey: "hud.bottomLeft", layout: .bottomLeftSixth),
        .init(.layout(.bottomRightSixth), labelKey: "hud.bottomRight", layout: .bottomRightSixth),
    ]

    static func items(for tier: Int) -> [TrackFlowHUDItem] {
        switch tier {
        case 2: return tier2
        case 3: return tier3
        default: return tier1
        }
    }
}

// MARK: - Cell / dots / badge views

/// Single card in the HUD grid: mini layout thumbnail (or glyph) + label.
private final class TrackFlowHUDCellView: NSView {
    var item: TrackFlowHUDItem?
    var isSelected = false {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 56, height: 46) }

    override func draw(_ dirtyRect: NSRect) {
        guard let item else { return }

        if isSelected {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 8, yRadius: 8)
            TrackFlowChrome.accentColor.withAlphaComponent(0.16).setFill()
            ring.fill()
            TrackFlowChrome.accentColor.setStroke()
            ring.lineWidth = 1.5
            ring.stroke()
        }

        // Thumbnail well.
        let thumb = NSRect(x: 5, y: 17, width: bounds.width - 10, height: 21)
        let well = NSBezierPath(roundedRect: thumb, xRadius: 3, yRadius: 3)
        NSColor.white.withAlphaComponent(0.12).setFill()
        well.fill()
        NSColor.white.withAlphaComponent(0.25).setStroke()
        well.lineWidth = 0.5
        well.stroke()

        let accent = isSelected
            ? TrackFlowChrome.accentColor
            : TrackFlowChrome.accentColor.withAlphaComponent(0.55)

        if let layout = item.layout {
            let n = layout.normalizedRect
            // NormalizedRect y grows downward; AppKit draw coords grow upward.
            let region = NSRect(
                x: thumb.minX + n.x * thumb.width,
                y: thumb.maxY - (n.y + n.h) * thumb.height,
                width: max(2, n.w * thumb.width),
                height: max(2, n.h * thumb.height)
            )
            let path = NSBezierPath(roundedRect: region.insetBy(dx: -0.5, dy: -0.5), xRadius: 2, yRadius: 2)
            accent.setFill()
            path.fill()
        } else if let glyph = item.glyph {
            drawGlyph(glyph, in: thumb, color: accent)
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .medium),
            .foregroundColor: isSelected ? NSColor.white : NSColor.white.withAlphaComponent(0.72),
        ]
        let str = L10n.text(item.labelKey) as NSString
        let s = str.size(withAttributes: attrs)
        str.draw(at: CGPoint(x: (bounds.width - s.width) / 2, y: 3), withAttributes: attrs)
    }

    private func drawGlyph(_ glyph: TrackFlowHUDGlyph, in r: NSRect, color: NSColor) {
        switch glyph {
        case .minimize:
            color.setFill()
            let bar = NSRect(x: r.minX + 7, y: r.minY + 4, width: r.width - 14, height: 2.5)
            NSBezierPath(roundedRect: bar, xRadius: 1.2, yRadius: 1.2).fill()

        case .displayPrevious, .displayNext:
            // Two mini displays + a directional chevron.
            let gap: CGFloat = 3
            let w = (r.width - 14 - gap) / 2
            let h = r.height * 0.6
            let y = r.midY - h / 2
            NSColor.white.withAlphaComponent(0.55).setStroke()
            for i in 0..<2 {
                let x = r.minX + 6 + CGFloat(i) * (w + gap)
                let p = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: 1.5, yRadius: 1.5)
                p.lineWidth = 1
                p.stroke()
            }
            color.setFill()
            let chevron = NSBezierPath()
            if glyph == .displayPrevious {
                chevron.move(to: CGPoint(x: r.minX + 1.5, y: r.midY))
                chevron.line(to: CGPoint(x: r.minX + 5.5, y: r.midY - 3))
                chevron.line(to: CGPoint(x: r.minX + 5.5, y: r.midY + 3))
            } else {
                chevron.move(to: CGPoint(x: r.maxX - 1.5, y: r.midY))
                chevron.line(to: CGPoint(x: r.maxX - 5.5, y: r.midY - 3))
                chevron.line(to: CGPoint(x: r.maxX - 5.5, y: r.midY + 3))
            }
            chevron.close()
            chevron.fill()

        case .vacant:
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 4, dy: 4), xRadius: 3, yRadius: 3)
            p.lineWidth = 1
            p.setLineDash([3, 2], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.6).setStroke()
            p.stroke()
        }
    }
}

/// Three-dot tier indicator (1 = halves, 2 = thirds, 3 = displays/sixths).
private final class TrackFlowTierDotsView: NSView {
    var tier = 1 {
        didSet { if tier != oldValue { needsDisplay = true } }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 8) }

    override func draw(_ dirtyRect: NSRect) {
        for i in 0..<3 {
            let rect = NSRect(x: CGFloat(i) * 14 + 3, y: 1, width: 6, height: 6)
            let path = NSBezierPath(ovalIn: rect)
            if i < tier {
                TrackFlowChrome.accentColor.setFill()
            } else {
                NSColor.white.withAlphaComponent(0.22).setFill()
            }
            path.fill()
        }
    }
}

/// Capsule badge for destructive / fullscreen TrackFlow selections.
private final class TrackFlowBadgeView: NSView {
    private var text = ""
    private var tint = NSColor.systemOrange

    override var intrinsicContentSize: NSSize {
        guard !text.isEmpty else { return .zero }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let s = (text as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(s.width) + 30, height: 26)
    }

    func configure(text: String, tint: NSColor) {
        self.text = text
        self.tint = tint
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        tint.withAlphaComponent(0.14).setFill()
        path.fill()
        tint.withAlphaComponent(0.65).setStroke()
        path.lineWidth = 1
        path.stroke()

        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: tint,
        ]
        let str = text as NSString
        let s = str.size(withAttributes: attrs)
        str.draw(at: CGPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: attrs)
    }
}

// MARK: - Preview outline panel

private final class TrackFlowPreviewOutlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1.5, dy: 1.5)
        guard rect.width > 2, rect.height > 2 else { return }
        let accent = TrackFlowChrome.accentColor
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        accent.withAlphaComponent(0.10).setFill()
        path.fill()
        accent.withAlphaComponent(0.85).setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

/// Lightweight reusable outline panel showing the target Quartz footprint while swiping.
@MainActor
public final class TrackFlowPreviewPanel {
    private let panel: NSPanel
    private let outlineView = TrackFlowPreviewOutlineView()

    public init() {
        panel = OverlayPanelFactory.makeBorderlessPanel()
        outlineView.autoresizingMask = [.width, .height]
        panel.contentView = outlineView
    }

    public func show(quartzFrame: CGRect) {
        apply(quartzFrame)
        panel.orderFrontRegardless()
    }

    public func update(quartzFrame: CGRect?) {
        guard let quartzFrame else {
            hide()
            return
        }
        show(quartzFrame: quartzFrame)
    }

    public func hide() {
        panel.orderOut(nil)
    }

    private func apply(_ quartzFrame: CGRect) {
        let flipY = DisplayCache.shared.snapshot.appKitFlipY
        let appKit = ScreenGeometry.quartzToAppKit(quartzFrame, appKitFlipY: flipY)
        guard appKit.width > 4, appKit.height > 4 else {
            hide()
            return
        }
        if panel.frame != appKit {
            panel.setFrame(appKit, display: false)
        }
        outlineView.needsDisplay = true
    }
}

// MARK: - TrackFlow HUD

/// Floating glassmorphic TrackFlow HUD.
/// Pre-warmed at first access; ignores all mouse events and never activates.
@MainActor
public final class TrackFlowHUD {
    public static let shared = TrackFlowHUD()

    private let panel: NSPanel
    private let effectView: NSVisualEffectView
    private let stackView: NSStackView
    private let dotsView = TrackFlowTierDotsView()
    private let badgeView = TrackFlowBadgeView()
    private let gridView = NSStackView()
    private var cells: [TrackFlowHUDCellView] = []
    private var currentTier = 0
    private var anchor: CGPoint = .zero
    private let previewPanel = TrackFlowPreviewPanel()

    private init() {
        panel = OverlayPanelFactory.makeBorderlessPanel()
        panel.setContentSize(NSSize(width: 240, height: 140))

        effectView = NSVisualEffectView(frame: .zero)
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 16
        effectView.layer?.masksToBounds = true

        stackView = NSStackView()
        stackView.orientation = .vertical
        stackView.alignment = .centerX
        stackView.spacing = 8
        stackView.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stackView.translatesAutoresizingMaskIntoConstraints = false

        gridView.orientation = .vertical
        gridView.alignment = .centerX
        gridView.spacing = 6

        badgeView.isHidden = true

        stackView.addArrangedSubview(dotsView)
        stackView.addArrangedSubview(badgeView)
        stackView.addArrangedSubview(gridView)

        effectView.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: effectView.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
        ])

        effectView.autoresizingMask = [.width, .height]
        panel.contentView = effectView

        // Pre-warm the grid for tier 1 so first show() is allocation-free.
        rebuildGrid(tier: 1)
        currentTier = 1
        dotsView.tier = 1
    }

    /// Show the HUD anchored above the Quartz scroll-start point.
    public func show(at quartzAnchor: CGPoint, tier: Int, selection: TrackFlowSelection, previewQuartzFrame: CGRect?) {
        anchor = quartzAnchor
        applyState(tier: tier, selection: selection)
        for cell in cells { cell.needsDisplay = true }
        if let previewQuartzFrame {
            previewPanel.show(quartzFrame: previewQuartzFrame)
        } else {
            previewPanel.hide()
        }
        present()
    }

    /// Update tier / selection / preview without moving the anchor.
    public func update(tier: Int, selection: TrackFlowSelection, previewQuartzFrame: CGRect?) {
        applyState(tier: tier, selection: selection)
        if let previewQuartzFrame {
            previewPanel.show(quartzFrame: previewQuartzFrame)
        } else {
            previewPanel.hide()
        }
        present()
    }

    public func hide() {
        panel.orderOut(nil)
        previewPanel.hide()
    }

    // MARK: - Internals

    private func applyState(tier: Int, selection: TrackFlowSelection) {
        if tier != currentTier {
            currentTier = tier
            dotsView.tier = tier
            rebuildGrid(tier: tier)
        }
        for cell in cells {
            cell.isSelected = cell.item?.selection == selection
        }
        if let badge = Self.badgeConfig(for: selection) {
            badgeView.configure(text: badge.text, tint: badge.tint)
            badgeView.isHidden = false
        } else {
            badgeView.isHidden = true
        }
    }

    private static func badgeConfig(for selection: TrackFlowSelection) -> (text: String, tint: NSColor)? {
        switch selection {
        case .closeWindowStage:
            return (L10n.text("hud.close"), .systemOrange)
        case .quitAppStage:
            return (L10n.text("hud.quit"), .systemRed)
        case .toggleFullscreen:
            return (L10n.text("hud.fullScreen"), .systemBlue)
        default:
            return nil
        }
    }

    private func rebuildGrid(tier: Int) {
        for view in gridView.arrangedSubviews {
            gridView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        cells.removeAll()

        let items = TrackFlowHUDItems.items(for: tier)
        let columns = items.count <= 8 ? 4 : 3
        var rows: [[NSView]] = []
        var row: [NSView] = []
        for item in items {
            let cell = TrackFlowHUDCellView()
            cell.item = item
            cells.append(cell)
            row.append(cell)
            if row.count == columns {
                rows.append(row)
                row = []
            }
        }
        if !row.isEmpty { rows.append(row) }

        for r in rows {
            let rowStack = NSStackView(views: r)
            rowStack.orientation = .horizontal
            rowStack.spacing = 6
            rowStack.alignment = .centerY
            gridView.addArrangedSubview(rowStack)
        }
    }

    private func present() {
        stackView.layoutSubtreeIfNeeded()
        let size = stackView.fittingSize
        positionPanel(size: size)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    /// Place the panel just above the Quartz anchor, clamped inside the screen's visible frame.
    private func positionPanel(size: NSSize) {
        let flipY = DisplayCache.shared.snapshot.appKitFlipY
        let p = ScreenGeometry.quartzToAppKit(anchor, appKitFlipY: flipY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) ?? NSScreen.main else { return }
        let vf = screen.visibleFrame

        var x = p.x - size.width / 2
        var y = p.y + 30
        x = min(max(x, vf.minX + 8), max(vf.minX + 8, vf.maxX - size.width - 8))
        if y + size.height > vf.maxY - 4 {
            // Not enough room above: flip below the anchor point.
            y = p.y - size.height - 30
        }
        y = min(max(y, vf.minY + 4), max(vf.minY + 4, vf.maxY - size.height - 4))

        panel.setFrame(NSRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size), display: false)
    }
}

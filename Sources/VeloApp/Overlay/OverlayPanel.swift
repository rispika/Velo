import Cocoa
import VeloCore

extension NSColor {
    /// Parse `#RRGGBB` / `RRGGBB` hex strings (e.g. `SettingsStore.config.accentHex`).
    public convenience init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt64(s, radix: 16) else { return nil }
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Shared factory for non-activating borderless overlay panels.
@MainActor
public enum OverlayPanelFactory {
    public static func makeBorderlessPanel(
        level: NSWindow.Level = .floating,
        ignoresMouseEvents: Bool = true,
        collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    ) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 8, height: 8),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.ignoresMouseEvents = ignoresMouseEvents
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = collectionBehavior
        return panel
    }
}

/// Rounded glass container shared by `FootprintOverlay` and `SnapIslandController`.
/// Hosts an `NSVisualEffectView` plus optional accent-tinted fill/border chrome layers.
final class GlassPanelContainerView: NSView {
    let effectView = NSVisualEffectView()
    private let fillLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()

    var cornerRadius: CGFloat = 14 {
        didSet { needsLayout = true }
    }
    var chromeFillColor: NSColor? {
        didSet { needsLayout = true }
    }
    var chromeBorderColor: NSColor? {
        didSet { needsLayout = true }
    }
    var chromeBorderWidth: CGFloat = 1.5 {
        didSet { needsLayout = true }
    }

    override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -3)

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        addSubview(effectView)

        layer?.addSublayer(fillLayer)
        layer?.addSublayer(borderLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        effectView.frame = bounds
        effectView.layer?.cornerRadius = cornerRadius
        effectView.layer?.masksToBounds = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let fillPath = CGPath(
            roundedRect: bounds,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        fillLayer.frame = bounds
        fillLayer.path = fillPath
        fillLayer.fillColor = chromeFillColor?.cgColor
        fillLayer.isHidden = chromeFillColor == nil

        let inset = max(0.5, chromeBorderWidth / 2)
        borderLayer.frame = bounds
        borderLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            cornerWidth: max(0, cornerRadius - inset),
            cornerHeight: max(0, cornerRadius - inset),
            transform: nil
        )
        borderLayer.strokeColor = chromeBorderColor?.cgColor
        borderLayer.lineWidth = chromeBorderWidth
        borderLayer.fillColor = nil
        borderLayer.isHidden = chromeBorderColor == nil

        layer?.shadowPath = fillPath
        CATransaction.commit()
    }
}

/// Reusable, pre-warmed borderless footprint preview panel.
/// Converts Quartz frames to AppKit ONLY at the `NSWindow` boundary.
@MainActor
public final class FootprintOverlay {
    public static let shared = FootprintOverlay()

    private let panel: NSPanel
    private let container: GlassPanelContainerView

    private init() {
        panel = OverlayPanelFactory.makeBorderlessPanel(
            collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        )
        panel.animationBehavior = .utilityWindow

        let c = GlassPanelContainerView(frame: .zero)
        c.cornerRadius = 12
        panel.contentView = c
        container = c
    }

    public var isVisible: Bool { panel.isVisible }

    /// Show or morph the footprint to `quartzFrame` (Quartz global coordinates).
    public func show(quartzFrame: CGRect, animated: Bool = true) {
        let animated = SettingsStore.shared.config.shouldAnimateSnap(requested: animated)
        let flip = DisplayCache.shared.snapshot.appKitFlipY
        let frame = ScreenGeometry.quartzToAppKit(quartzFrame, appKitFlipY: flip)

        let accent = NSColor(hexString: SettingsStore.shared.config.accentHex) ?? .systemBlue
        container.chromeFillColor = accent.withAlphaComponent(0.16)
        container.chromeBorderColor = accent.withAlphaComponent(0.9)
        container.chromeBorderWidth = 2
        container.cornerRadius = 12
        container.needsLayout = true

        let wasVisible = panel.isVisible
        if animated && wasVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: false)
            }
        } else {
            panel.setFrame(frame, display: false)
        }

        if !wasVisible {
            panel.alphaValue = 0
            panel.orderFront(nil)
            guard animated else {
                panel.alphaValue = 1
                return
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    public func hide() {
        panel.orderOut(nil)
        panel.alphaValue = 1
    }
}

import Cocoa
import QuartzCore
import VeloCore

/// Shared macOS-native circular close button with mathematically centered vector `×` geometry.
/// Avoids font-baseline drift and provides cohesive styling across Dock Preview and Mission Control.
@MainActor
public final class VeloCloseButton: NSView {
    public enum Style {
        /// Refined dark frosted-glass circular disc (24×24 pt) for Mission Control thumbnails.
        /// Stays understated at rest and highlights to macOS red only on direct pointer hover.
        case floatingGlass
        /// Crisp circular header button (20×20 pt) embedded in Dock Preview card headers.
        /// Clearly legible at rest, elevates on card hover, and turns macOS red on direct hover.
        case cardHeader
    }

    public var onClick: (@MainActor () -> Void)?

    private let style: Style
    private let crossLayer = CAShapeLayer()
    private var isHovered = false
    private var isPressed = false
    private var isParentHovered = false

    public init(style: Style) {
        self.style = style
        let side: CGFloat = style == .floatingGlass ? 24 : 20
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false

        crossLayer.fillColor = nil
        crossLayer.lineCap = .round
        crossLayer.lineJoin = .round
        crossLayer.lineWidth = style == .floatingGlass ? 1.65 : 1.5
        crossLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.addSublayer(crossLayer)

        if style == .cardHeader {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }
        applyAppearance(animated: false)
        needsLayout = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isFlipped: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func accessibilityLabel() -> String? {
        style == .cardHeader ? L10n.text("action.closeWindow") : super.accessibilityLabel()
    }

    public override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.contentsScale = scale
        crossLayer.contentsScale = scale
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let side = min(bounds.width, bounds.height)
        layer?.cornerRadius = side * 0.5
        crossLayer.frame = bounds
        if style == .floatingGlass {
            layer?.shadowPath = CGPath(ellipseIn: bounds, transform: nil)
        }

        // Mathematical center of the circle — 0.0pt baseline offset on all DPIs.
        let cx = crossLayer.bounds.midX
        let cy = crossLayer.bounds.midY
        let halfArm: CGFloat = style == .floatingGlass ? 3.8 : 3.4
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cx - halfArm, y: cy - halfArm))
        path.addLine(to: CGPoint(x: cx + halfArm, y: cy + halfArm))
        path.move(to: CGPoint(x: cx + halfArm, y: cy - halfArm))
        path.addLine(to: CGPoint(x: cx - halfArm, y: cy + halfArm))
        crossLayer.path = path
        CATransaction.commit()
    }

    /// Updates subtle contrast boost when the enclosing preview card is hovered.
    public func setParentHovered(_ hovered: Bool) {
        guard isParentHovered != hovered else { return }
        isParentHovered = hovered
        applyAppearance(animated: false)
    }

    /// Resets transient hover and press visuals when the control is reused.
    public func resetInteractionState() {
        isHovered = false
        isPressed = false
        layer?.removeAllAnimations()
        crossLayer.removeAllAnimations()
        applyAppearance(animated: false)
    }

    public func setPointerHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        if !hovered { isPressed = false }
        applyAppearance(animated: true)
    }

    private func applyAppearance(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.10)
        }

        switch style {
        case .floatingGlass:
            let bg: NSColor
            let border: NSColor
            let stroke: NSColor
            if isPressed {
                bg = NSColor(calibratedRed: 0.78, green: 0.21, blue: 0.24, alpha: 0.96)
                border = NSColor.white.withAlphaComponent(0.28)
                stroke = NSColor.white
            } else if isHovered {
                bg = NSColor(calibratedRed: 0.89, green: 0.27, blue: 0.29, alpha: 0.96)
                border = NSColor.white.withAlphaComponent(0.32)
                stroke = NSColor.white
            } else {
                bg = NSColor(calibratedWhite: 0.14, alpha: 0.84)
                border = NSColor.white.withAlphaComponent(0.24)
                stroke = NSColor.white.withAlphaComponent(0.94)
            }
            layer?.backgroundColor = bg.cgColor
            layer?.borderWidth = 0.75
            layer?.borderColor = border.cgColor
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.34
            layer?.shadowRadius = 4
            layer?.shadowOffset = CGSize(width: 0, height: -1)
            crossLayer.strokeColor = stroke.cgColor

        case .cardHeader:
            let bg: NSColor
            let border: NSColor
            let stroke: NSColor
            if isPressed {
                bg = NSColor(calibratedRed: 0.78, green: 0.21, blue: 0.24, alpha: 0.96)
                border = NSColor.white.withAlphaComponent(0.24)
                stroke = NSColor.white
            } else if isHovered {
                bg = NSColor(calibratedRed: 0.89, green: 0.27, blue: 0.29, alpha: 0.94)
                border = NSColor.white.withAlphaComponent(0.26)
                stroke = NSColor.white
            } else if isParentHovered {
                bg = NSColor.white.withAlphaComponent(0.22)
                border = NSColor.white.withAlphaComponent(0.24)
                stroke = NSColor.white.withAlphaComponent(0.95)
            } else {
                bg = NSColor.white.withAlphaComponent(0.14)
                border = NSColor.white.withAlphaComponent(0.16)
                stroke = NSColor.white.withAlphaComponent(0.84)
            }
            layer?.backgroundColor = bg.cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = border.cgColor
            layer?.shadowOpacity = 0
            crossLayer.strokeColor = stroke.cgColor
        }

        CATransaction.commit()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    public override func mouseEntered(with event: NSEvent) {
        setPointerHovered(true)
    }

    public override func mouseExited(with event: NSEvent) {
        setPointerHovered(false)
    }

    public override func mouseDown(with event: NSEvent) {
        isPressed = true
        applyAppearance(animated: false)
        onClick?()
    }

    public override func mouseUp(with event: NSEvent) {
        isPressed = false
        applyAppearance(animated: false)
    }
}

import CoreGraphics
import Foundation

/// Edge where the macOS Dock can reside.
public enum DockEdge: String, Sendable, Codable, Equatable {
    case bottom, left, right, unknown
}

/// Side where macOS Stage Manager recent-apps strip resides.
public enum StageManagerSide: String, Sendable, Codable, Equatable {
    case none, left, right
}

/// Cardinal direction for multi-display navigation and gestures.
public enum CardinalDirection: String, Sendable, Codable, Equatable, CaseIterable {
    case left, right, up, down
}

/// Immutable geometry snapshot of a single physical display in Quartz Global Coordinates
/// (origin = top-left of primary display, +X right, +Y down).
public struct DisplayInfo: Sendable, Equatable, Identifiable {
    public let id: CGDirectDisplayID
    public let uuid: String
    /// Full physical display bounds in Quartz global points (used for edge detection).
    public let bounds: CGRect
    /// System visible frame (excludes menu bar & Dock) in Quartz global points.
    public let visibleFrame: CGRect
    /// Effective tiling work area (visibleFrame minus optional Stage Manager strip).
    public let workArea: CGRect
    /// Safe area below camera housing / notch if present (equals bounds on non-notched displays).
    public let safeFrame: CGRect
    /// Auxiliary top-left / top-right regions flanking a notch (nil when unnotched).
    public let auxiliaryTopLeft: CGRect?
    public let auxiliaryTopRight: CGRect?
    public let backingScale: CGFloat
    public let dockEdge: DockEdge
    public let stageManagerSide: StageManagerSide
    public let isPrimary: Bool

    public init(
        id: CGDirectDisplayID,
        uuid: String,
        bounds: CGRect,
        visibleFrame: CGRect,
        workArea: CGRect,
        safeFrame: CGRect,
        auxiliaryTopLeft: CGRect? = nil,
        auxiliaryTopRight: CGRect? = nil,
        backingScale: CGFloat = 2.0,
        dockEdge: DockEdge = .bottom,
        stageManagerSide: StageManagerSide = .none,
        isPrimary: Bool = false
    ) {
        self.id = id
        self.uuid = uuid
        self.bounds = bounds
        self.visibleFrame = visibleFrame
        self.workArea = workArea
        self.safeFrame = safeFrame
        self.auxiliaryTopLeft = auxiliaryTopLeft
        self.auxiliaryTopRight = auxiliaryTopRight
        self.backingScale = backingScale
        self.dockEdge = dockEdge
        self.stageManagerSide = stageManagerSide
        self.isPrimary = isPrimary
    }

    /// Top-center anchor rect for Floating Snap Island, avoiding notch camera housing.
    public var islandAnchorRect: CGRect {
        let menuBarHeight = max(0, visibleFrame.minY - bounds.minY)
        let notchHeight = max(0, safeFrame.minY - bounds.minY)
        let topY = bounds.minY + max(menuBarHeight, notchHeight)
        return CGRect(x: bounds.midX - 180, y: topY, width: 360, height: 48)
    }
}

/// Complete, generation-tagged multi-display topology in Quartz Global Coordinates.
public struct DisplaySnapshot: Sendable, Equatable {
    public let generation: UInt64
    public let primaryID: CGDirectDisplayID
    /// Primary display height used as the sole Quartz <-> AppKit Y-flip pivot.
    public let appKitFlipY: CGFloat
    public let displays: [DisplayInfo]

    public init(
        generation: UInt64,
        primaryID: CGDirectDisplayID,
        appKitFlipY: CGFloat,
        displays: [DisplayInfo]
    ) {
        self.generation = generation
        self.primaryID = primaryID
        self.appKitFlipY = appKitFlipY
        self.displays = displays
    }

    public static let empty = DisplaySnapshot(generation: 0, primaryID: 0, appKitFlipY: 0, displays: [])

    public func hasDockEdge(_ screen: DisplayInfo) -> Bool {
        let bounds = screen.bounds
        guard screen.dockEdge == .left || screen.dockEdge == .right else { return true }
        return !displays.contains { other in
            guard other.id != screen.id, other.bounds.minY < bounds.maxY,
                  other.bounds.maxY > bounds.minY else { return false }
            return screen.dockEdge == .left
                ? abs(other.bounds.maxX - bounds.minX) < 1
                : abs(other.bounds.minX - bounds.maxX) < 1
        }
    }

    public func dockHoverZone(for screen: DisplayInfo, hiddenTileSize: CGFloat?) -> CGRect? {
        guard hasDockEdge(screen) else { return nil }
        let b = screen.bounds, visible = screen.visibleFrame
        let thickness = hiddenTileSize.map { max(72, $0 + 28) }
        switch screen.dockEdge {
        case .left:
            let w = thickness ?? max(64, visible.minX - b.minX + 18)
            return CGRect(x: b.minX, y: b.minY, width: w, height: b.height)
        case .right:
            let w = thickness ?? max(64, b.maxX - visible.maxX + 18)
            return CGRect(x: b.maxX - w, y: b.minY, width: w, height: b.height)
        case .bottom, .unknown:
            let h = thickness ?? max(72, b.maxY - visible.maxY + 20)
            return CGRect(x: b.minX, y: b.maxY - h, width: b.width, height: h)
        }
    }

    public var primary: DisplayInfo? {
        displays.first(where: { $0.id == primaryID }) ?? displays.first
    }

    public func display(withID id: CGDirectDisplayID) -> DisplayInfo? {
        displays.first(where: { $0.id == id })
    }

    public func display(withUUID uuid: String) -> DisplayInfo? {
        displays.first(where: { $0.uuid == uuid })
    }

    /// Display containing `point` in Quartz global coordinates (falls back to nearest edge).
    public func display(containing point: CGPoint) -> DisplayInfo? {
        if let exact = displays.first(where: { $0.bounds.contains(point) }) {
            return exact
        }
        return displays.min { lhs, rhs in
            ScreenGeometry.squaredDistance(from: point, to: lhs.bounds)
                < ScreenGeometry.squaredDistance(from: point, to: rhs.bounds)
        }
    }

    /// Display owning the largest intersection area with `rect` (Quartz coordinates).
    public func display(for rect: CGRect) -> DisplayInfo? {
        guard !displays.isEmpty else { return nil }
        var best: DisplayInfo?
        var bestArea: CGFloat = -1
        for d in displays {
            let inter = d.bounds.intersection(rect)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > bestArea {
                bestArea = area
                best = d
            }
        }
        if bestArea > 0 { return best }
        return display(containing: CGPoint(x: rect.midX, y: rect.midY))
    }

    /// Resolve adjacent display either cyclically (next/prev) or directionally (for stacked/side displays).
    public func neighbor(from currentID: CGDirectDisplayID, offset: Int) -> DisplayInfo? {
        guard displays.count > 1,
              let idx = displays.firstIndex(where: { $0.id == currentID }) else {
            return display(withID: currentID) ?? primary
        }
        let next = ((idx + offset) % displays.count + displays.count) % displays.count
        return displays[next]
    }

    /// Directional neighbor in Quartz global space (handles vertical stacks & side-by-side setups).
    public func neighbor(from currentID: CGDirectDisplayID, direction: CardinalDirection) -> DisplayInfo? {
        guard let current = display(withID: currentID) else { return primary }
        let origin = CGPoint(x: current.bounds.midX, y: current.bounds.midY)
        let candidates = displays.filter { other in
            guard other.id != current.id else { return false }
            let c = CGPoint(x: other.bounds.midX, y: other.bounds.midY)
            switch direction {
            case .left:  return c.x < origin.x - 1
            case .right: return c.x > origin.x + 1
            case .up:    return c.y < origin.y - 1
            case .down:  return c.y > origin.y + 1
            }
        }
        return candidates.min { a, b in
            let ca = CGPoint(x: a.bounds.midX, y: a.bounds.midY)
            let cb = CGPoint(x: b.bounds.midX, y: b.bounds.midY)
            return hypot(ca.x - origin.x, ca.y - origin.y) < hypot(cb.x - origin.x, cb.y - origin.y)
        }
    }

    /// Returns true if another display sits directly below `display` at horizontal coordinate `x`.
    public func hasDisplayBelow(_ display: DisplayInfo, atX x: CGFloat, tolerance: CGFloat = 2) -> Bool {
        let bottomY = display.bounds.maxY
        return displays.contains { other in
            other.id != display.id
                && abs(other.bounds.minY - bottomY) <= tolerance
                && x >= other.bounds.minX - tolerance
                && x <= other.bounds.maxX + tolerance
        }
    }
}

/// Pure coordinate conversion & Stage Manager inset mathematics.
public enum ScreenGeometry {
    public static func switcherWidth(fitting: CGFloat, display: DisplayInfo?) -> CGFloat {
        min(fitting, max(1, (display?.workArea.width ?? 1200) - 48))
    }

    /// Default Stage Manager strip width when macOS does not already inset visibleFrame.
    public static let defaultStageManagerStripWidth: CGFloat = 172

    /// Convert AppKit global rect (bottom-left primary origin) to Quartz global rect (top-left primary origin).
    @inline(__always)
    public static func appKitToQuartz(_ rect: CGRect, appKitFlipY: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: appKitFlipY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Convert Quartz global rect (top-left primary origin) to AppKit global rect (bottom-left primary origin).
    @inline(__always)
    public static func quartzToAppKit(_ rect: CGRect, appKitFlipY: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: appKitFlipY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Convert AppKit global point to Quartz global point.
    @inline(__always)
    public static func appKitToQuartz(_ point: CGPoint, appKitFlipY: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: appKitFlipY - point.y)
    }

    /// Convert Quartz global point to AppKit global point.
    @inline(__always)
    public static func quartzToAppKit(_ point: CGPoint, appKitFlipY: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: appKitFlipY - point.y)
    }

    /// Compute effective tiling workArea from bounds + visibleFrame + Stage Manager policy.
    /// Avoids double-counting if macOS already inset `visibleFrame` on the Stage Manager side.
    public static func computeWorkArea(
        bounds: CGRect,
        visibleFrame: CGRect,
        respectStageManager: Bool,
        stageManagerEnabled: Bool,
        stageManagerStripHidden: Bool,
        dockEdge: DockEdge,
        stripWidth: CGFloat = defaultStageManagerStripWidth
    ) -> (workArea: CGRect, side: StageManagerSide) {
        guard respectStageManager, stageManagerEnabled, !stageManagerStripHidden else {
            return (visibleFrame, .none)
        }
        // macOS puts Stage Manager on the right when Dock is on the left, otherwise on the left.
        let side: StageManagerSide = (dockEdge == .left) ? .right : .left
        var work = visibleFrame
        switch side {
        case .left:
            let existingInset = visibleFrame.minX - bounds.minX
            let needed = max(0, stripWidth - existingInset)
            if needed > 0 && work.width > needed + 320 {
                work.origin.x += needed
                work.size.width -= needed
            }
        case .right:
            let existingInset = bounds.maxX - visibleFrame.maxX
            let needed = max(0, stripWidth - existingInset)
            if needed > 0 && work.width > needed + 320 {
                work.size.width -= needed
            }
        case .none:
            break
        }
        return (work, side)
    }

    @inline(__always)
    public static func squaredDistance(from p: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - p.x, 0, p.x - rect.maxX)
        let dy = max(rect.minY - p.y, 0, p.y - rect.maxY)
        return dx * dx + dy * dy
    }

    /// Transfer a window frame from `source` display to `destination` display,
    /// preserving proportional placement and clamping cleanly inside `destination.workArea`.
    public static func transferFrame(
        _ frame: CGRect,
        from source: DisplayInfo,
        to destination: DisplayInfo,
        preserveProportions: Bool = true
    ) -> CGRect {
        let src = source.workArea
        let dst = destination.workArea
        guard src.width > 1, src.height > 1 else {
            return CGRect(
                x: dst.minX,
                y: dst.minY,
                width: min(frame.width, dst.width),
                height: min(frame.height, dst.height)
            )
        }
        let targetW: CGFloat
        let targetH: CGFloat
        if preserveProportions {
            targetW = min(dst.width, max(240, (frame.width / src.width) * dst.width))
            targetH = min(dst.height, max(180, (frame.height / src.height) * dst.height))
        } else {
            targetW = min(dst.width, frame.width)
            targetH = min(dst.height, frame.height)
        }
        let rx = (frame.minX - src.minX) / src.width
        let ry = (frame.minY - src.minY) / src.height
        let x = clamp(dst.minX + rx * dst.width, min: dst.minX, max: dst.maxX - targetW)
        let y = clamp(dst.minY + ry * dst.height, min: dst.minY, max: dst.maxY - targetH)
        return CGRect(x: x.rounded(), y: y.rounded(), width: targetW.rounded(), height: targetH.rounded())
    }

    @inline(__always)
    public static func clamp(_ v: CGFloat, min lo: CGFloat, max hi: CGFloat) -> CGFloat {
        if hi < lo { return lo }
        return Swift.min(Swift.max(v, lo), hi)
    }
}

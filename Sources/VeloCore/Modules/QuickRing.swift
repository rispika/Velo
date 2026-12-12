import Foundation

public enum RingKey: UInt16, CaseIterable, Codable, Sendable {
    case off = 0, f6 = 97, f7 = 98, f8 = 100, f13 = 105, f14 = 107, f15 = 113
}

/// Clockwise, in Quartz coordinates. The center is a cancellation zone.
public enum RingSector: Int, CaseIterable, Sendable {
    case right, lastThird, bottom, firstThird, left, maximize, top, nextDisplay

    public static func center(at point: CGPoint, in workArea: CGRect) -> CGPoint {
        let safe = workArea.insetBy(dx: 112, dy: 112)
        return CGPoint(x: workArea.width <= 224 ? workArea.midX : min(max(point.x, safe.minX), safe.maxX),
                       y: workArea.height <= 224 ? workArea.midY : min(max(point.y, safe.minY), safe.maxY))
    }

    public static func select(from center: CGPoint, to point: CGPoint) -> Self? {
        let x = point.x - center.x, y = point.y - center.y
        guard hypot(x, y) >= 22 else { return nil }
        return Self(rawValue: (Int((atan2(y, x) * 4 / .pi).rounded()) + 8) % 8)
    }

    public var action: SnapAction {
        let layouts: [LayoutID] = [.rightHalf, .lastThird, .bottomHalf, .firstThird,
                                   .leftHalf, .maximize, .topHalf]
        return self == .nextDisplay ? .moveDisplayOffset(1) : .layout(layouts[rawValue], allowCycle: false)
    }

    public static func target(at point: CGPoint, windows: [WindowDescriptor], excluded: Set<String> = []) -> WindowDescriptor? {
        guard let first = windows.first(where: { $0.state.isVisible && !$0.state.isMinimized &&
            $0.frame?.contains(point) == true }), !first.state.isFullscreen,
              !excluded.contains(first.owner.bundleID) else { return nil }
        return first
    }
}

import CoreGraphics

public enum IslandPreset: String, Codable, CaseIterable, Sendable {
    case standard, wide, combined
}

/// Geometry and hit-testing in panel-local points, with the origin at the top left.
public struct SnapIslandModel: Sendable {
    public enum Category: CaseIterable, Sendable {
        case halvesHorizontal, quarters, halvesVertical, maximize, thirds, wide, left70, right70

        fileprivate var layouts: [LayoutID] {
            switch self {
            case .halvesHorizontal: [.leftHalf, .rightHalf]
            case .quarters: [.topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter]
            case .halvesVertical: [.topHalf, .bottomHalf]
            case .maximize: [.maximize]
            case .wide: [.firstFourth, .centerHalf, .lastFourth]
            case .left70: [.left70, .right30]
            case .right70: [.left30, .right70]
            case .thirds: [.firstThird, .centerThird, .lastThird]
            }
        }
    }

    public struct CornerRadii: Equatable, Sendable {
        public let topLeft: CGFloat
        public let topRight: CGFloat
        public let bottomLeft: CGFloat
        public let bottomRight: CGFloat
    }

    public struct Zone: Equatable, Sendable {
        public let layout: LayoutID
        public let frame: CGRect
        public let cornerRadii: CornerRadii
    }

    public struct Card: Sendable {
        public let category: Category
        public let frame: CGRect
        public let innerBounds: CGRect
        public let zones: [Zone]
    }

    public static let cardCornerRadius: CGFloat = 10

    public let bounds: CGRect
    public let cards: [Card]

    public init(preset: IslandPreset = .standard) {
        let horizontalPadding: CGFloat = 14
        let verticalPadding: CGFloat = 12
        let cardWidth: CGFloat = 112
        let cardHeight: CGFloat = 70
        let cardSpacing: CGFloat = 12
        let bezelInset: CGFloat = 5
        let seam: CGFloat = 4
        let outerRadius: CGFloat = 6
        let seamRadius: CGFloat = 2.5
        let categories: [Category] = switch preset {
        case .standard: [.halvesHorizontal, .quarters, .halvesVertical, .maximize, .thirds]
        case .wide: [.thirds, .wide, .left70, .right70, .maximize]
        case .combined: Category.allCases
        }

        bounds = CGRect(
            x: 0, y: 0,
            width: 2 * horizontalPadding + CGFloat(categories.count) * (cardWidth + cardSpacing) - cardSpacing,
            height: 2 * verticalPadding + cardHeight
        )
        cards = categories.enumerated().map { index, category in
            let frame = CGRect(
                x: horizontalPadding + CGFloat(index) * (cardWidth + cardSpacing),
                y: verticalPadding, width: cardWidth, height: cardHeight
            )
            let inner = frame.insetBy(dx: bezelInset, dy: bezelInset)
            let zones = category.layouts.map { layout in
                let rect = layout.normalizedRect
                // Include one seam in the pitch, then subtract it from the tile span.
                let pitchX = inner.width + seam
                let pitchY = inner.height + seam
                return Zone(
                    layout: layout,
                    frame: CGRect(
                        x: inner.minX + rect.x * pitchX, y: inner.minY + rect.y * pitchY,
                        width: rect.w * pitchX - seam, height: rect.h * pitchY - seam
                    ),
                    cornerRadii: CornerRadii(
                        topLeft: rect.x == 0 && rect.y == 0 ? outerRadius : seamRadius,
                        topRight: rect.x + rect.w == 1 && rect.y == 0 ? outerRadius : seamRadius,
                        bottomLeft: rect.x == 0 && rect.y + rect.h == 1 ? outerRadius : seamRadius,
                        bottomRight: rect.x + rect.w == 1 && rect.y + rect.h == 1 ? outerRadius : seamRadius
                    )
                )
            }
            return Card(category: category, frame: frame, innerBounds: inner, zones: zones)
        }
    }

    public static func selection(zone: Zone?, inTopBand: Bool) -> LayoutID? {
        zone?.layout ?? (inTopBand ? .maximize : nil)
    }

    /// Resolve explicit corner intent before consulting the asynchronous vacancy cache.
    public static func edgeAction(
        at point: CGPoint, bounds: CGRect, threshold: CGFloat, vacancy: () -> VacantSlot?
    ) -> SnapAction? {
        if let layout = corner(at: point, bounds: bounds, threshold: threshold) {
            return .layout(layout, allowCycle: false)
        }
        let layout: LayoutID
        if point.x - bounds.minX <= threshold { layout = .leftHalf }
        else if bounds.maxX - point.x <= threshold { layout = .rightHalf }
        else if point.y - bounds.minY <= threshold { layout = .maximize }
        else if bounds.maxY - point.y <= threshold { layout = .bottomHalf }
        else { return nil }
        if let slot = vacancy() { return .fillVacant(slot) }
        return .layout(layout, allowCycle: false)
    }

    private static func corner(at point: CGPoint, bounds: CGRect, threshold: CGFloat) -> LayoutID? {
        let top = point.y - bounds.minY <= threshold
        guard top || bounds.maxY - point.y <= threshold else { return nil }
        if point.x - bounds.minX <= threshold { return top ? .topLeftQuarter : .bottomLeftQuarter }
        if bounds.maxX - point.x <= threshold { return top ? .topRightQuarter : .bottomRightQuarter }
        return nil
    }

    public func hitTest(panelPoint point: CGPoint) -> Zone? {
        guard let card = cards.first(where: { $0.innerBounds.contains(point) }) else { return nil }
        if let zone = card.zones.first(where: { $0.frame.contains(point) }) { return zone }

        // Equal distances resolve in display order, including at the center of the quarter seams.
        return card.zones.min {
            ScreenGeometry.squaredDistance(from: point, to: $0.frame)
                < ScreenGeometry.squaredDistance(from: point, to: $1.frame)
        }
    }
}

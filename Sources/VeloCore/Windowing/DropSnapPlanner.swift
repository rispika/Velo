import Foundation

public struct DropSnapPlanner: Sendable {
    public let plan: PlacementPlan
    public let groupIDs: Set<WindowID>

    public static func resolve(window: WindowDescriptor, point: CGPoint, displays: DisplaySnapshot,
                               visible: [WindowDescriptor], gap: CGFloat) -> Self? {
        guard !window.state.isFullscreen, let screen = displays.displays.first(where: { $0.bounds.contains(point) }),
              !screen.workArea.isEmpty else { return nil }
        let area = screen.workArea
        let x = (point.x - area.minX) / area.width, y = (point.y - area.minY) / area.height
        let layout: LayoutID
        if x < 0.25 {
            layout = y < 0.25 ? .topLeftQuarter : y > 0.75 ? .bottomLeftQuarter : .leftHalf
        } else if x > 0.75 {
            layout = y < 0.25 ? .topRightQuarter : y > 0.75 ? .bottomRightQuarter : .rightHalf
        } else {
            layout = y < 0.25 ? .topHalf : y > 0.75 ? .bottomHalf : .maximize
        }
        guard let single = SnapPlanner.plan(action: .layout(layout, allowCycle: false), target: window,
            displays: displays, gap: gap, preferredDisplayID: screen.id) else { return nil }
        var placements = single.placements
        let tiles: [LayoutID] = [.leftHalf, .rightHalf, .topHalf, .bottomHalf,
                                 .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter]
        // CG order is front to back. Select only disjoint tiles sharing a side.
        for other in visible where layout != .maximize && other.id != window.id && other.state.isVisible
            && !other.state.isMinimized && !other.state.isFullscreen {
            guard let f = other.frame, displays.display(for: f)?.id == screen.id else { continue }
            for tile in tiles {
                let t = tile.normalizedRect.resolved(in: area, gap: gap)
                guard abs(t.minX - f.minX) <= 6, abs(t.minY - f.minY) <= 6,
                      abs(t.maxX - f.maxX) <= 6, abs(t.maxY - f.maxY) <= 6,
                      !placements.contains(where: { $0.targetFrame.insetBy(dx: 2, dy: 2).intersects(t) }),
                      placements.contains(where: {
                          let r = $0.targetFrame
                          return r.insetBy(dx: -gap - 2, dy: 2).intersects(t)
                              || r.insetBy(dx: 2, dy: -gap - 2).intersects(t)
                      }) else { continue }
                placements.append(WindowPlacement(windowID: other.id, targetFrame: t,
                    targetDisplayID: screen.id, recordHistory: true))
                break
            }
        }
        return Self(plan: PlacementPlan(generation: displays.generation, placements: placements, resolvedLayout: layout),
                    groupIDs: placements.count > 1 ? Set(placements.map(\.windowID)) : [])
    }
}

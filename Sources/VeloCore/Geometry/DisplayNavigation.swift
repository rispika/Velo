import CoreGraphics
import Foundation

/// Pure multi-display topology, cross-display window mapping, and batch placement planning.
/// All rectangles are in Quartz global coordinates (origin = top-left of primary display,
/// +X right, +Y down). No AppKit, Accessibility, or window-server state is touched here.
public enum DisplayNavigation {

    // MARK: - Physical display topology

    /// Find the nearest physically adjacent display in `direction` using real Quartz bounds.
    ///
    /// A candidate must:
    /// 1. Lie in the requested half-plane relative to the source display center.
    /// 2. Have positive perpendicular projection overlap with the source display
    ///    (this prevents diagonal/L-shaped screens from being treated as directly adjacent).
    ///
    /// Ties prefer the smallest edge gap, then the largest overlap, then the best center alignment.
    public static func adjacentDisplay(
        from source: DisplayInfo,
        in displays: [DisplayInfo],
        direction: CardinalDirection
    ) -> DisplayInfo? {
        let s = source.bounds
        guard s.width > 1, s.height > 1, s.minX.isFinite, s.minY.isFinite else { return nil }

        var best: (display: DisplayInfo, gap: CGFloat, overlap: CGFloat, alignment: CGFloat)?
        let epsilon: CGFloat = 0.5

        for candidate in displays where candidate.id != source.id {
            let c = candidate.bounds
            guard c.width > 1, c.height > 1, c.minX.isFinite, c.minY.isFinite else { continue }

            let gap: CGFloat
            let overlap: CGFloat
            let alignment: CGFloat

            switch direction {
            case .left:
                guard c.midX < s.midX - epsilon else { continue }
                gap = max(0, s.minX - c.maxX)
                overlap = min(s.maxY, c.maxY) - max(s.minY, c.minY)
                alignment = abs(c.midY - s.midY)
            case .right:
                guard c.midX > s.midX + epsilon else { continue }
                gap = max(0, c.minX - s.maxX)
                overlap = min(s.maxY, c.maxY) - max(s.minY, c.minY)
                alignment = abs(c.midY - s.midY)
            case .up:
                guard c.midY < s.midY - epsilon else { continue }
                gap = max(0, s.minY - c.maxY)
                overlap = min(s.maxX, c.maxX) - max(s.minX, c.minX)
                alignment = abs(c.midX - s.midX)
            case .down:
                guard c.midY > s.midY + epsilon else { continue }
                gap = max(0, c.minY - s.maxY)
                overlap = min(s.maxX, c.maxX) - max(s.minX, c.minX)
                alignment = abs(c.midX - s.midX)
            }

            // Require meaningful perpendicular projection overlap so corner-touching
            // displays in an L-shape are never chosen as directly adjacent.
            guard overlap > 1 else { continue }

            if let current = best {
                let improved: Bool
                if gap < current.gap - 0.5 {
                    improved = true
                } else if abs(gap - current.gap) <= 0.5 {
                    if overlap > current.overlap + 0.5 {
                        improved = true
                    } else if abs(overlap - current.overlap) <= 0.5 {
                        if alignment < current.alignment - 0.5 {
                            improved = true
                        } else if abs(alignment - current.alignment) <= 0.5 {
                            improved = candidate.id < current.display.id
                        } else {
                            improved = false
                        }
                    } else {
                        improved = false
                    }
                } else {
                    improved = false
                }
                if improved {
                    best = (candidate, gap, overlap, alignment)
                }
            } else {
                best = (candidate, gap, overlap, alignment)
            }
        }
        return best?.display
    }

    // MARK: - Relative geometry

    /// Convert a window frame to its proportional coordinates inside `display.workArea`.
    @inline(__always)
    public static func normalizedRect(of frame: CGRect, in display: DisplayInfo) -> NormalizedRect {
        let area = display.workArea
        guard area.width > 1, area.height > 1, area.width.isFinite, area.height.isFinite,
              frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite else {
            return NormalizedRect(x: 0, y: 0, w: 1, h: 1)
        }
        return NormalizedRect(
            x: (frame.minX - area.minX) / area.width,
            y: (frame.minY - area.minY) / area.height,
            w: frame.width / area.width,
            h: frame.height / area.height
        )
    }

    /// Resolve a proportional rect into a clamped pixel frame inside `display.workArea`.
    public static func resolvedFrame(
        for rect: NormalizedRect,
        in display: DisplayInfo,
        minWidth: CGFloat = 120,
        minHeight: CGFloat = 80
    ) -> CGRect {
        let area = display.workArea
        guard area.width > 1, area.height > 1 else { return area }

        let safeMinW = min(max(1, minWidth), area.width)
        let safeMinH = min(max(1, minHeight), area.height)
        let width = ScreenGeometry.clamp(rect.w * area.width, min: safeMinW, max: area.width)
        let height = ScreenGeometry.clamp(rect.h * area.height, min: safeMinH, max: area.height)
        let w = min(area.width, max(1, width.rounded()))
        let h = min(area.height, max(1, height.rounded()))
        let rawX = area.minX + rect.x * area.width
        let rawY = area.minY + rect.y * area.height
        let x = ScreenGeometry.clamp(rawX.rounded(), min: area.minX, max: max(area.minX, area.maxX - w))
        let y = ScreenGeometry.clamp(rawY.rounded(), min: area.minY, max: max(area.minY, area.maxY - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Map a frame across displays while preserving its proportional position and size intent.
    /// The result is always safely contained inside `destination.workArea` and never exceeds its bounds.
    public static func mappedFrame(
        _ frame: CGRect,
        from source: DisplayInfo,
        to destination: DisplayInfo,
        preserveProportions: Bool = true,
        minWidth: CGFloat = 240,
        minHeight: CGFloat = 180
    ) -> CGRect {
        let src = source.workArea
        let dst = destination.workArea
        guard dst.width > 1, dst.height > 1 else { return dst }
        guard src.width > 1, src.height > 1,
              frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite else {
            let w = min(dst.width, max(1, frame.width.isFinite ? frame.width : dst.width))
            let h = min(dst.height, max(1, frame.height.isFinite ? frame.height : dst.height))
            return CGRect(x: dst.minX, y: dst.minY, width: w, height: h)
        }

        let ratioW = frame.width / src.width
        let ratioH = frame.height / src.height
        let safeMinW = min(max(1, minWidth), dst.width)
        let safeMinH = min(max(1, minHeight), dst.height)

        let width: CGFloat
        let height: CGFloat
        if preserveProportions {
            width = ScreenGeometry.clamp(ratioW * dst.width, min: safeMinW, max: dst.width)
            height = ScreenGeometry.clamp(ratioH * dst.height, min: safeMinH, max: dst.height)
        } else {
            width = min(dst.width, max(1, frame.width))
            height = min(dst.height, max(1, frame.height))
        }

        let w = min(dst.width, max(1, width.rounded()))
        let h = min(dst.height, max(1, height.rounded()))

        // Map the leading edge proportionally, then clamp so the window never leaves the work area.
        let relX = (frame.minX - src.minX) / src.width
        let relY = (frame.minY - src.minY) / src.height
        let rawX = dst.minX + relX * dst.width
        let rawY = dst.minY + relY * dst.height
        let x = ScreenGeometry.clamp(rawX.rounded(), min: dst.minX, max: max(dst.minX, dst.maxX - w))
        let y = ScreenGeometry.clamp(rawY.rounded(), min: dst.minY, max: max(dst.minY, dst.maxY - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Standard visible windows

    /// Standard, visible, non-minimized, non-fullscreen windows owned by `display`.
    public static func standardVisibleWindows(
        on display: DisplayInfo,
        in windows: [WindowDescriptor]
    ) -> [WindowDescriptor] {
        windows.filter { window in
            guard window.state.isVisible, !window.state.isMinimized, !window.state.isFullscreen,
                  let frame = window.frame, frame.width >= 60, frame.height >= 40,
                  frame.minX.isFinite, frame.minY.isFinite else { return false }
            if let displayID = window.displayID {
                return displayID == display.id
            }
            let intersection = display.workArea.intersection(frame)
            return !intersection.isNull && intersection.width * intersection.height > 10_000
        }
    }

    // MARK: - Single window physical direction move

    /// Plan moving one window to the nearest physical display in `direction`.
    public static func planMoveWindow(
        _ window: WindowDescriptor,
        displays: DisplaySnapshot,
        direction: CardinalDirection,
        recordHistory: Bool = true
    ) -> PlacementPlan? {
        guard let frame = window.frame,
              let source = window.displayID.flatMap({ displays.display(withID: $0) })
                ?? displays.display(for: frame),
              let destination = adjacentDisplay(from: source, in: displays.displays, direction: direction)
        else { return nil }
        let frameOnDestination = mappedFrame(frame, from: source, to: destination)
        return PlacementPlan(
            generation: displays.generation,
            placements: [WindowPlacement(
                windowID: window.id,
                targetFrame: frameOnDestination,
                targetDisplayID: destination.id,
                recordHistory: recordHistory
            )]
        )
    }

    // MARK: - Batch screen migration & display swap

    /// Plan moving every standard visible window on `source` to `destination`, preserving relative placement.
    public static func planMoveWindows(
        _ windows: [WindowDescriptor],
        from source: DisplayInfo,
        to destination: DisplayInfo,
        generation: UInt64
    ) -> PlacementPlan? {
        let moving = standardVisibleWindows(on: source, in: windows)
        guard !moving.isEmpty else { return nil }
        var placements: [WindowPlacement] = []
        placements.reserveCapacity(moving.count)
        for window in moving {
            guard let frame = window.frame else { continue }
            placements.append(WindowPlacement(
                windowID: window.id,
                targetFrame: mappedFrame(frame, from: source, to: destination),
                targetDisplayID: destination.id
            ))
        }
        guard !placements.isEmpty else { return nil }
        return PlacementPlan(generation: generation, placements: placements)
    }

    /// Plan batch migrating all standard visible windows from `currentID` to its physical neighbor in `direction`.
    public static func planMoveScreenWindows(
        _ windows: [WindowDescriptor],
        from currentID: CGDirectDisplayID,
        direction: CardinalDirection,
        displays: DisplaySnapshot
    ) -> PlacementPlan? {
        guard let source = displays.display(withID: currentID),
              let destination = adjacentDisplay(from: source, in: displays.displays, direction: direction) else {
            return nil
        }
        return planMoveWindows(windows, from: source, to: destination, generation: displays.generation)
    }

    /// Plan swapping all standard visible windows between two displays, preserving relative placement.
    public static func planSwapDisplaysWindows(
        _ windows: [WindowDescriptor],
        between firstID: CGDirectDisplayID,
        and secondID: CGDirectDisplayID,
        displays: DisplaySnapshot
    ) -> PlacementPlan? {
        guard firstID != secondID,
              let first = displays.display(withID: firstID),
              let second = displays.display(withID: secondID) else { return nil }
        let onFirst = standardVisibleWindows(on: first, in: windows)
        let onSecond = standardVisibleWindows(on: second, in: windows)
        guard !onFirst.isEmpty || !onSecond.isEmpty else { return nil }

        var placements: [WindowPlacement] = []
        placements.reserveCapacity(onFirst.count + onSecond.count)
        for window in onFirst {
            guard let frame = window.frame else { continue }
            placements.append(WindowPlacement(
                windowID: window.id,
                targetFrame: mappedFrame(frame, from: first, to: second),
                targetDisplayID: second.id
            ))
        }
        for window in onSecond {
            guard let frame = window.frame else { continue }
            placements.append(WindowPlacement(
                windowID: window.id,
                targetFrame: mappedFrame(frame, from: second, to: first),
                targetDisplayID: first.id
            ))
        }
        guard !placements.isEmpty else { return nil }
        return PlacementPlan(generation: displays.generation, placements: placements)
    }

    /// Plan swapping all standard visible windows between `currentID` and the next display in snapshot order.
    public static func planSwapWithNextDisplay(
        _ windows: [WindowDescriptor],
        from currentID: CGDirectDisplayID,
        displays: DisplaySnapshot
    ) -> PlacementPlan? {
        guard displays.displays.count > 1,
              let current = displays.display(withID: currentID),
              let next = displays.neighbor(from: current.id, offset: 1),
              next.id != current.id else { return nil }
        return planSwapDisplaysWindows(windows, between: current.id, and: next.id, displays: displays)
    }
}

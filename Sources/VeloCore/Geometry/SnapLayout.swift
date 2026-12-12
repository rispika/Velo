import CoreGraphics
import Foundation

/// Fractional layout rectangle inside a display's Quartz `workArea` (0,0 = top-left, 1,1 = bottom-right).
/// Replaces 60+ boilerplate `*Calculation` classes with a single zero-allocation value type.
public struct NormalizedRect: Sendable, Hashable, Codable {
    public var x: CGFloat
    public var y: CGFloat
    public var w: CGFloat
    public var h: CGFloat

    public init(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var maxX: CGFloat { x + w }
    public var maxY: CGFloat { y + h }

    /// Resolve to a pixel-snapped Quartz frame inside `workArea` using a **single shared seam width** (`gap`):
    /// outer screen borders get `gap`, and internal seams between adjacent tiles get `gap` total (`gap / 2` per side).
    public func resolved(in workArea: CGRect, gap: CGFloat) -> CGRect {
        let g = max(0, gap)
        let eps: CGFloat = 0.0005
        let leftInset: CGFloat   = x <= eps ? g : g * 0.5
        let rightInset: CGFloat  = (1 - maxX) <= eps ? g : g * 0.5
        let topInset: CGFloat    = y <= eps ? g : g * 0.5
        let bottomInset: CGFloat = (1 - maxY) <= eps ? g : g * 0.5

        let rx = workArea.minX + x * workArea.width + leftInset
        let ry = workArea.minY + y * workArea.height + topInset
        let rw = max(120, w * workArea.width - leftInset - rightInset)
        let rh = max(80, h * workArea.height - topInset - bottomInset)
        return CGRect(x: rx.rounded(), y: ry.rounded(), width: rw.rounded(), height: rh.rounded())
    }

    /// Build a custom merged grid span (used by Floating Snap Island custom micro-grid selector).
    public static func gridSpan(
        columns: Int,
        rows: Int,
        colRange: ClosedRange<Int>,
        rowRange: ClosedRange<Int>
    ) -> NormalizedRect {
        let c = max(1, columns)
        let r = max(1, rows)
        let c0 = max(0, min(c - 1, colRange.lowerBound))
        let c1 = max(c0, min(c - 1, colRange.upperBound))
        let r0 = max(0, min(r - 1, rowRange.lowerBound))
        let r1 = max(r0, min(r - 1, rowRange.upperBound))
        return NormalizedRect(
            x: CGFloat(c0) / CGFloat(c),
            y: CGFloat(r0) / CGFloat(r),
            w: CGFloat(c1 - c0 + 1) / CGFloat(c),
            h: CGFloat(r1 - r0 + 1) / CGFloat(r)
        )
    }

    /// Compare two frames for approximate tiling match (tolerance in points).
    public func matches(frame: CGRect, in workArea: CGRect, gap: CGFloat, tolerance: CGFloat = 18) -> Bool {
        let target = resolved(in: workArea, gap: gap)
        return abs(frame.minX - target.minX) <= tolerance
            && abs(frame.minY - target.minY) <= tolerance
            && abs(frame.width - target.width) <= tolerance
            && abs(frame.height - target.height) <= tolerance
    }
}

/// Built-in snap layouts and extended presets. Raw values are stable for persistence.
public enum LayoutID: String, CaseIterable, Sendable, Codable, Identifiable {
    case left70, right30, left30, right70
    // Core halves & maximize
    case leftHalf, rightHalf, topHalf, bottomHalf, centerHalf
    case maximize, almostMaximize, maximizeHeight, center

    // Thirds (horizontal + two-thirds + vertical)
    case firstThird, centerThird, lastThird
    case firstTwoThirds, lastTwoThirds
    case topThird, middleThirdV, bottomThird

    // Fourths (quarters + columns + three-fourths)
    case topLeftQuarter, topRightQuarter, bottomLeftQuarter, bottomRightQuarter
    case firstFourth, secondFourth, thirdFourth, lastFourth
    case firstThreeFourths, lastThreeFourths

    // Sixths (3x2 grid + two-sixths)
    case topLeftSixth, topCenterSixth, topRightSixth
    case bottomLeftSixth, bottomCenterSixth, bottomRightSixth
    case topLeftTwoSixths, topRightTwoSixths, bottomLeftTwoSixths, bottomRightTwoSixths

    // Eighths (4x2 grid)
    case topLeftEighth, topCenterLeftEighth, topCenterRightEighth, topRightEighth
    case bottomLeftEighth, bottomCenterLeftEighth, bottomCenterRightEighth, bottomRightEighth

    // Ninths (3x3 grid)
    case topLeftNinth, topCenterNinth, topRightNinth
    case middleLeftNinth, middleCenterNinth, middleRightNinth
    case bottomLeftNinth, bottomCenterNinth, bottomRightNinth

    public var id: String { rawValue }

    public var normalizedRect: NormalizedRect {
        switch self {
        case .left70: return .gridSpan(columns: 10, rows: 1, colRange: 0...6, rowRange: 0...0)
        case .right30: return .gridSpan(columns: 10, rows: 1, colRange: 7...9, rowRange: 0...0)
        case .left30: return .gridSpan(columns: 10, rows: 1, colRange: 0...2, rowRange: 0...0)
        case .right70: return .gridSpan(columns: 10, rows: 1, colRange: 3...9, rowRange: 0...0)
        // Halves & maximize
        case .leftHalf:              return NormalizedRect(x: 0, y: 0, w: 0.5, h: 1)
        case .rightHalf:             return NormalizedRect(x: 0.5, y: 0, w: 0.5, h: 1)
        case .topHalf:               return NormalizedRect(x: 0, y: 0, w: 1, h: 0.5)
        case .bottomHalf:            return NormalizedRect(x: 0, y: 0.5, w: 1, h: 0.5)
        case .centerHalf:            return .gridSpan(columns: 4, rows: 1, colRange: 1...2, rowRange: 0...0)
        case .maximize:              return NormalizedRect(x: 0, y: 0, w: 1, h: 1)
        case .almostMaximize:        return NormalizedRect(x: 0.05, y: 0.05, w: 0.9, h: 0.9)
        case .maximizeHeight:        return NormalizedRect(x: 0, y: 0, w: 1, h: 1) // Special width-preserving in planner
        case .center:                return NormalizedRect(x: 0.2, y: 0.125, w: 0.6, h: 0.75)

        // Thirds
        case .firstThird:            return NormalizedRect(x: 0, y: 0, w: 1.0 / 3, h: 1)
        case .centerThird:           return NormalizedRect(x: 1.0 / 3, y: 0, w: 1.0 / 3, h: 1)
        case .lastThird:             return NormalizedRect(x: 2.0 / 3, y: 0, w: 1.0 / 3, h: 1)
        case .firstTwoThirds:        return NormalizedRect(x: 0, y: 0, w: 2.0 / 3, h: 1)
        case .lastTwoThirds:         return NormalizedRect(x: 1.0 / 3, y: 0, w: 2.0 / 3, h: 1)
        case .topThird:              return NormalizedRect(x: 0, y: 0, w: 1, h: 1.0 / 3)
        case .middleThirdV:          return NormalizedRect(x: 0, y: 1.0 / 3, w: 1, h: 1.0 / 3)
        case .bottomThird:           return NormalizedRect(x: 0, y: 2.0 / 3, w: 1, h: 1.0 / 3)

        // Fourths
        case .topLeftQuarter:        return NormalizedRect(x: 0, y: 0, w: 0.5, h: 0.5)
        case .topRightQuarter:       return NormalizedRect(x: 0.5, y: 0, w: 0.5, h: 0.5)
        case .bottomLeftQuarter:     return NormalizedRect(x: 0, y: 0.5, w: 0.5, h: 0.5)
        case .bottomRightQuarter:    return NormalizedRect(x: 0.5, y: 0.5, w: 0.5, h: 0.5)
        case .firstFourth:           return NormalizedRect(x: 0, y: 0, w: 0.25, h: 1)
        case .secondFourth:          return NormalizedRect(x: 0.25, y: 0, w: 0.25, h: 1)
        case .thirdFourth:           return NormalizedRect(x: 0.5, y: 0, w: 0.25, h: 1)
        case .lastFourth:            return NormalizedRect(x: 0.75, y: 0, w: 0.25, h: 1)
        case .firstThreeFourths:     return NormalizedRect(x: 0, y: 0, w: 0.75, h: 1)
        case .lastThreeFourths:      return NormalizedRect(x: 0.25, y: 0, w: 0.75, h: 1)

        // Sixths
        case .topLeftSixth:          return NormalizedRect(x: 0, y: 0, w: 1.0 / 3, h: 0.5)
        case .topCenterSixth:        return NormalizedRect(x: 1.0 / 3, y: 0, w: 1.0 / 3, h: 0.5)
        case .topRightSixth:         return NormalizedRect(x: 2.0 / 3, y: 0, w: 1.0 / 3, h: 0.5)
        case .bottomLeftSixth:       return NormalizedRect(x: 0, y: 0.5, w: 1.0 / 3, h: 0.5)
        case .bottomCenterSixth:     return NormalizedRect(x: 1.0 / 3, y: 0.5, w: 1.0 / 3, h: 0.5)
        case .bottomRightSixth:      return NormalizedRect(x: 2.0 / 3, y: 0.5, w: 1.0 / 3, h: 0.5)
        case .topLeftTwoSixths:      return NormalizedRect(x: 0, y: 0, w: 2.0 / 3, h: 0.5)
        case .topRightTwoSixths:     return NormalizedRect(x: 1.0 / 3, y: 0, w: 2.0 / 3, h: 0.5)
        case .bottomLeftTwoSixths:   return NormalizedRect(x: 0, y: 0.5, w: 2.0 / 3, h: 0.5)
        case .bottomRightTwoSixths:  return NormalizedRect(x: 1.0 / 3, y: 0.5, w: 2.0 / 3, h: 0.5)

        // Eighths
        case .topLeftEighth:         return NormalizedRect(x: 0, y: 0, w: 0.25, h: 0.5)
        case .topCenterLeftEighth:   return NormalizedRect(x: 0.25, y: 0, w: 0.25, h: 0.5)
        case .topCenterRightEighth:  return NormalizedRect(x: 0.5, y: 0, w: 0.25, h: 0.5)
        case .topRightEighth:        return NormalizedRect(x: 0.75, y: 0, w: 0.25, h: 0.5)
        case .bottomLeftEighth:      return NormalizedRect(x: 0, y: 0.5, w: 0.25, h: 0.5)
        case .bottomCenterLeftEighth:return NormalizedRect(x: 0.25, y: 0.5, w: 0.25, h: 0.5)
        case .bottomCenterRightEighth:return NormalizedRect(x: 0.5, y: 0.5, w: 0.25, h: 0.5)
        case .bottomRightEighth:     return NormalizedRect(x: 0.75, y: 0.5, w: 0.25, h: 0.5)

        // Ninths
        case .topLeftNinth:          return NormalizedRect(x: 0, y: 0, w: 1.0 / 3, h: 1.0 / 3)
        case .topCenterNinth:        return NormalizedRect(x: 1.0 / 3, y: 0, w: 1.0 / 3, h: 1.0 / 3)
        case .topRightNinth:         return NormalizedRect(x: 2.0 / 3, y: 0, w: 1.0 / 3, h: 1.0 / 3)
        case .middleLeftNinth:       return NormalizedRect(x: 0, y: 1.0 / 3, w: 1.0 / 3, h: 1.0 / 3)
        case .middleCenterNinth:     return NormalizedRect(x: 1.0 / 3, y: 1.0 / 3, w: 1.0 / 3, h: 1.0 / 3)
        case .middleRightNinth:      return NormalizedRect(x: 2.0 / 3, y: 1.0 / 3, w: 1.0 / 3, h: 1.0 / 3)
        case .bottomLeftNinth:       return NormalizedRect(x: 0, y: 2.0 / 3, w: 1.0 / 3, h: 1.0 / 3)
        case .bottomCenterNinth:     return NormalizedRect(x: 1.0 / 3, y: 2.0 / 3, w: 1.0 / 3, h: 1.0 / 3)
        case .bottomRightNinth:      return NormalizedRect(x: 2.0 / 3, y: 2.0 / 3, w: 1.0 / 3, h: 1.0 / 3)
        }
    }

    /// Subsequent-execution cycle chain (pressing the same hotkey repeatedly cycles widths smoothly).
    public var cycleSequence: [LayoutID] {
        switch self {
        case .leftHalf:   return [.leftHalf, .firstTwoThirds, .firstThird]
        case .rightHalf:  return [.rightHalf, .lastTwoThirds, .lastThird]
        case .topHalf:    return [.topHalf, .topThird]
        case .bottomHalf: return [.bottomHalf, .bottomThird]
        case .maximize:   return [.maximize, .almostMaximize]
        case .center:     return [.center, .centerHalf, .almostMaximize]
        default:          return [self]
        }
    }

    public var displayName: String {
        switch self {
        case .left70, .right30, .left30, .right70: return L10n.text("layout." + rawValue)
        case .leftHalf: return L10n.text("layout.leftHalf")
        case .rightHalf: return L10n.text("layout.rightHalf")
        case .topHalf: return L10n.text("layout.topHalf")
        case .bottomHalf: return L10n.text("layout.bottomHalf")
        case .centerHalf: return L10n.text("layout.centerHalf")
        case .maximize: return L10n.text("layout.maximize")
        case .almostMaximize: return L10n.text("layout.almostMaximize")
        case .maximizeHeight: return L10n.text("layout.maximizeHeight")
        case .center: return L10n.text("layout.center")
        case .firstThird: return L10n.text("layout.firstThird")
        case .centerThird: return L10n.text("layout.centerThird")
        case .lastThird: return L10n.text("layout.lastThird")
        case .firstTwoThirds: return L10n.text("layout.firstTwoThirds")
        case .lastTwoThirds: return L10n.text("layout.lastTwoThirds")
        case .topThird: return L10n.text("layout.topThird")
        case .middleThirdV: return L10n.text("layout.middleThirdV")
        case .bottomThird: return L10n.text("layout.bottomThird")
        case .topLeftQuarter: return L10n.text("layout.topLeftQuarter")
        case .topRightQuarter: return L10n.text("layout.topRightQuarter")
        case .bottomLeftQuarter: return L10n.text("layout.bottomLeftQuarter")
        case .bottomRightQuarter: return L10n.text("layout.bottomRightQuarter")
        case .firstFourth: return L10n.text("layout.firstFourth")
        case .secondFourth: return L10n.text("layout.secondFourth")
        case .thirdFourth: return L10n.text("layout.thirdFourth")
        case .lastFourth: return L10n.text("layout.lastFourth")
        case .firstThreeFourths: return L10n.text("layout.firstThreeFourths")
        case .lastThreeFourths: return L10n.text("layout.lastThreeFourths")
        case .topLeftSixth: return L10n.text("layout.topLeftSixth")
        case .topCenterSixth: return L10n.text("layout.topCenterSixth")
        case .topRightSixth: return L10n.text("layout.topRightSixth")
        case .bottomLeftSixth: return L10n.text("layout.bottomLeftSixth")
        case .bottomCenterSixth: return L10n.text("layout.bottomCenterSixth")
        case .bottomRightSixth: return L10n.text("layout.bottomRightSixth")
        case .topLeftTwoSixths: return L10n.text("layout.topLeftTwoSixths")
        case .topRightTwoSixths: return L10n.text("layout.topRightTwoSixths")
        case .bottomLeftTwoSixths: return L10n.text("layout.bottomLeftTwoSixths")
        case .bottomRightTwoSixths: return L10n.text("layout.bottomRightTwoSixths")
        case .topLeftEighth: return L10n.text("layout.topLeftEighth")
        case .topCenterLeftEighth: return L10n.text("layout.topCenterLeftEighth")
        case .topCenterRightEighth: return L10n.text("layout.topCenterRightEighth")
        case .topRightEighth: return L10n.text("layout.topRightEighth")
        case .bottomLeftEighth: return L10n.text("layout.bottomLeftEighth")
        case .bottomCenterLeftEighth: return L10n.text("layout.bottomCenterLeftEighth")
        case .bottomCenterRightEighth: return L10n.text("layout.bottomCenterRightEighth")
        case .bottomRightEighth: return L10n.text("layout.bottomRightEighth")
        case .topLeftNinth: return L10n.text("layout.topLeftNinth")
        case .topCenterNinth: return L10n.text("layout.topCenterNinth")
        case .topRightNinth: return L10n.text("layout.topRightNinth")
        case .middleLeftNinth: return L10n.text("layout.middleLeftNinth")
        case .middleCenterNinth: return L10n.text("layout.middleCenterNinth")
        case .middleRightNinth: return L10n.text("layout.middleRightNinth")
        case .bottomLeftNinth: return L10n.text("layout.bottomLeftNinth")
        case .bottomCenterNinth: return L10n.text("layout.bottomCenterNinth")
        case .bottomRightNinth: return L10n.text("layout.bottomRightNinth")
        }
    }
}

/// Multi-window auto-tile presets (+20% power feature).
public enum AutoTilePreset: String, CaseIterable, Sendable, Codable, Identifiable {
    case wide, left70, right70
    case twoColumns
    case threeColumns
    case masterAndStack
    case quadGrid

    public var id: String { rawValue }

    public var slots: [NormalizedRect] {
        switch self {
        case .wide: return [LayoutID.centerHalf, .firstFourth, .lastFourth].map(\.normalizedRect)
        case .left70: return [LayoutID.left70, .right30].map(\.normalizedRect)
        case .right70: return [LayoutID.left30, .right70].map(\.normalizedRect)
        case .twoColumns:
            return [LayoutID.leftHalf.normalizedRect, LayoutID.rightHalf.normalizedRect]
        case .threeColumns:
            return [
                LayoutID.firstThird.normalizedRect,
                LayoutID.centerThird.normalizedRect,
                LayoutID.lastThird.normalizedRect,
            ]
        case .masterAndStack:
            return [
                LayoutID.leftHalf.normalizedRect,
                LayoutID.topRightQuarter.normalizedRect,
                LayoutID.bottomRightQuarter.normalizedRect,
            ]
        case .quadGrid:
            return [
                LayoutID.topLeftQuarter.normalizedRect,
                LayoutID.topRightQuarter.normalizedRect,
                LayoutID.bottomLeftQuarter.normalizedRect,
                LayoutID.bottomRightQuarter.normalizedRect,
            ]
        }
    }
}

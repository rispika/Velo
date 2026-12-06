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
        // Halves & maximize
        case .leftHalf:              return NormalizedRect(x: 0, y: 0, w: 0.5, h: 1)
        case .rightHalf:             return NormalizedRect(x: 0.5, y: 0, w: 0.5, h: 1)
        case .topHalf:               return NormalizedRect(x: 0, y: 0, w: 1, h: 0.5)
        case .bottomHalf:            return NormalizedRect(x: 0, y: 0.5, w: 1, h: 0.5)
        case .centerHalf:            return NormalizedRect(x: 0.25, y: 0, w: 0.5, h: 1)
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
        case .leftHalf: return "左半屏"
        case .rightHalf: return "右半屏"
        case .topHalf: return "上半屏"
        case .bottomHalf: return "下半屏"
        case .centerHalf: return "居中半屏"
        case .maximize: return "最大化"
        case .almostMaximize: return "近似最大化"
        case .maximizeHeight: return "高度最大化"
        case .center: return "居中"
        case .firstThird: return "左三分之一"
        case .centerThird: return "中三分之一"
        case .lastThird: return "右三分之一"
        case .firstTwoThirds: return "左三分之二"
        case .lastTwoThirds: return "右三分之二"
        case .topThird: return "上三分之一"
        case .middleThirdV: return "中横三分之一"
        case .bottomThird: return "下三分之一"
        case .topLeftQuarter: return "左上四分之一"
        case .topRightQuarter: return "右上四分之一"
        case .bottomLeftQuarter: return "左下四分之一"
        case .bottomRightQuarter: return "右下四分之一"
        case .firstFourth: return "左四分之一列"
        case .secondFourth: return "中左四分之一列"
        case .thirdFourth: return "中右四分之一列"
        case .lastFourth: return "右四分之一列"
        case .firstThreeFourths: return "左四分之三"
        case .lastThreeFourths: return "右四分之三"
        case .topLeftSixth: return "左上六分之一"
        case .topCenterSixth: return "中上六分之一"
        case .topRightSixth: return "右上六分之一"
        case .bottomLeftSixth: return "左下六分之一"
        case .bottomCenterSixth: return "中下六分之一"
        case .bottomRightSixth: return "右下六分之一"
        case .topLeftTwoSixths: return "左上三分之二"
        case .topRightTwoSixths: return "右上三分之二"
        case .bottomLeftTwoSixths: return "左下三分之二"
        case .bottomRightTwoSixths: return "右下三分之二"
        case .topLeftEighth: return "左上八分之一"
        case .topCenterLeftEighth: return "中左上八分之一"
        case .topCenterRightEighth: return "中右上八分之一"
        case .topRightEighth: return "右上八分之一"
        case .bottomLeftEighth: return "左下八分之一"
        case .bottomCenterLeftEighth: return "中左下八分之一"
        case .bottomCenterRightEighth: return "中右下八分之一"
        case .bottomRightEighth: return "右下八分之一"
        case .topLeftNinth: return "左上九宫格"
        case .topCenterNinth: return "中上九宫格"
        case .topRightNinth: return "右上九宫格"
        case .middleLeftNinth: return "中左九宫格"
        case .middleCenterNinth: return "正中九宫格"
        case .middleRightNinth: return "中右九宫格"
        case .bottomLeftNinth: return "左下九宫格"
        case .bottomCenterNinth: return "中下九宫格"
        case .bottomRightNinth: return "右下九宫格"
        }
    }
}

/// Multi-window auto-tile presets (+20% power feature).
public enum AutoTilePreset: String, CaseIterable, Sendable, Codable, Identifiable {
    case twoColumns
    case threeColumns
    case masterAndStack
    case quadGrid

    public var id: String { rawValue }

    public var slots: [NormalizedRect] {
        switch self {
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

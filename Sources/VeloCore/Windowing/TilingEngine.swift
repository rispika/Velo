import CoreGraphics
import Foundation

/// Stable identity of a running app instance (PID + launch epoch avoids PID reuse collisions).
public struct AppInstanceID: Sendable, Hashable, Codable {
    public let pid: pid_t
    public let bundleID: String
    public let launchEpochMS: Int64

    public init(pid: pid_t, bundleID: String, launchEpochMS: Int64 = 0) {
        self.pid = pid
        self.bundleID = bundleID
        self.launchEpochMS = launchEpochMS
    }
}

/// Stable lifetime identity of a window (CGWindowID preferred; falls back to synthesized index token).
public struct WindowID: Sendable, Hashable, Codable {
    public let rawValue: UInt64
    public init(_ rawValue: UInt64) { self.rawValue = rawValue }
    public init(cgWindowID: CGWindowID, pid: pid_t) {
        self.rawValue = (UInt64(UInt32(bitPattern: pid)) << 32) | UInt64(cgWindowID)
    }
    public var cgWindowID: CGWindowID { CGWindowID(rawValue & 0xFFFF_FFFF) }
    public var pid: pid_t { pid_t(bitPattern: UInt32((rawValue >> 32) & 0xFFFF_FFFF)) }
}

public enum TriState: UInt8, Sendable, Codable, Equatable {
    case unknown = 0
    case unsupported = 1
    case supported = 2
}

public struct WindowCapabilities: Sendable, Equatable, Codable {
    public var movable: TriState
    public var resizable: TriState
    public var closable: TriState
    public var minimizable: TriState
    public var fullscreenable: TriState

    public init(
        movable: TriState = .unknown,
        resizable: TriState = .unknown,
        closable: TriState = .unknown,
        minimizable: TriState = .unknown,
        fullscreenable: TriState = .unknown
    ) {
        self.movable = movable
        self.resizable = resizable
        self.closable = closable
        self.minimizable = minimizable
        self.fullscreenable = fullscreenable
    }

    public static let standard = WindowCapabilities(
        movable: .supported, resizable: .supported,
        closable: .supported, minimizable: .supported, fullscreenable: .supported
    )
}

public struct WindowState: Sendable, Equatable, Codable {
    public var isMinimized: Bool
    public var isFullscreen: Bool
    public var isFocused: Bool
    public var isVisible: Bool

    public init(
        isMinimized: Bool = false,
        isFullscreen: Bool = false,
        isFocused: Bool = false,
        isVisible: Bool = true
    ) {
        self.isMinimized = isMinimized
        self.isFullscreen = isFullscreen
        self.isFocused = isFocused
        self.isVisible = isVisible
    }
}

/// Pure, Sendable window snapshot (AX handles never cross into VeloCore).
public struct WindowDescriptor: Sendable, Equatable, Identifiable {
    public let id: WindowID
    public let owner: AppInstanceID
    public let cgID: CGWindowID?
    public let frame: CGRect?
    public let title: String?
    public let displayID: CGDirectDisplayID?
    public let capabilities: WindowCapabilities
    public let state: WindowState
    public let generation: UInt64

    public init(
        id: WindowID,
        owner: AppInstanceID,
        cgID: CGWindowID? = nil,
        frame: CGRect? = nil,
        title: String? = nil,
        displayID: CGDirectDisplayID? = nil,
        capabilities: WindowCapabilities = .standard,
        state: WindowState = WindowState(),
        generation: UInt64 = 0
    ) {
        self.id = id
        self.owner = owner
        self.cgID = cgID
        self.frame = frame
        self.title = title
        self.displayID = displayID
        self.capabilities = capabilities
        self.state = state
        self.generation = generation
    }
}

/// Edge identifier for incremental resize actions.
public enum WindowEdge: String, Sendable, Codable, Equatable {
    case left, right, top, bottom
}

/// Seam orientation in a tiled layout (2-window split or 4-window cross intersection).
public enum SeamKind: Sendable, Equatable {
    case vertical(x: CGFloat, yRange: ClosedRange<CGFloat>)
    case horizontal(y: CGFloat, xRange: ClosedRange<CGFloat>)
    case intersection(center: CGPoint)
}

/// Detected live seam between adjacent tiled windows (used by TrackFlow Split Divider).
public struct TileSeam: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayID: CGDirectDisplayID
    public let kind: SeamKind

    public func handleRect(anchor: CGPoint, windows: [WindowDescriptor]) -> CGRect {
        var gap: CGFloat = 0
        if case .intersection = kind, quadWindows.count == 4,
           let left = windows.first(where: { $0.id == quadWindows[0] })?.frame,
           let right = windows.first(where: { $0.id == quadWindows[1] })?.frame {
            gap = right.minX - left.maxX
        }
        return handleRect(anchor: anchor, gap: gap)
    }

    public func handleRect(anchor: CGPoint, gap: CGFloat) -> CGRect {
        switch kind {
        case .vertical:
            return CGRect(x: anchor.x - 5, y: anchor.y - 42, width: 10, height: 84)
        case .horizontal:
            return CGRect(x: anchor.x - 42, y: anchor.y - 5, width: 84, height: 10)
        case .intersection(let center):
            let r = max(6, min(14, gap * 0.5 + 5))
            return CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
        }
    }

    public let leftOrTopWindows: [WindowID]
    public let rightOrBottomWindows: [WindowID]
    /// For 4-window intersection: topLeft, topRight, bottomLeft, bottomRight.
    public let quadWindows: [WindowID]

    public init(
        id: String,
        displayID: CGDirectDisplayID,
        kind: SeamKind,
        leftOrTopWindows: [WindowID],
        rightOrBottomWindows: [WindowID],
        quadWindows: [WindowID] = []
    ) {
        self.id = id
        self.displayID = displayID
        self.kind = kind
        self.leftOrTopWindows = leftOrTopWindows
        self.rightOrBottomWindows = rightOrBottomWindows
        self.quadWindows = quadWindows
    }
}

/// Vacant slot suggested by the shared tiling model (used by Edge Snap, Snap Island, TrackFlow).
public struct VacantSlot: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayID: CGDirectDisplayID
    public let normalized: NormalizedRect
    public let resolvedFrame: CGRect
    public let label: String

    public init(id: String, displayID: CGDirectDisplayID, normalized: NormalizedRect, resolvedFrame: CGRect, label: String) {
        self.id = id
        self.displayID = displayID
        self.normalized = normalized
        self.resolvedFrame = resolvedFrame
        self.label = label
    }
}

/// Pure placement action (geometry mutations).
public enum SnapAction: Sendable, Equatable {
    case layout(LayoutID, allowCycle: Bool = true)
    case custom(NormalizedRect)
    case moveDisplay(CGDirectDisplayID)
    case moveDisplayDirection(CardinalDirection)
    case moveDisplayOffset(Int)
    case moveBy(CGVector)
    case resizeBy(WindowEdge, CGFloat)
    case scale(delta: CGFloat)
    case restore
    case fillVacant(VacantSlot)
    case reflowAfterClose(closedWindowID: WindowID, remaining: [WindowDescriptor])
    case autoTile(AutoTilePreset, windows: [WindowDescriptor])
}

/// Non-geometric window/app lifecycle commands (strictly separated from SnapAction).
public enum WindowCommand: Sendable, Equatable {
    case close(WindowID)
    case minimize(WindowID)
    case unminimize(WindowID)
    case focus(WindowID)
    case toggleNativeFullscreen(WindowID)
    case quitApp(AppInstanceID)
    case hideApp(AppInstanceID)
    case hideOtherApps(except: AppInstanceID)
    case toggleHideAll
}

/// A single planned window frame mutation.
public struct WindowPlacement: Sendable, Equatable {
    public let windowID: WindowID
    public let targetFrame: CGRect
    public let targetDisplayID: CGDirectDisplayID
    public let recordHistory: Bool
    public let isMaximize: Bool

    public init(
        windowID: WindowID,
        targetFrame: CGRect,
        targetDisplayID: CGDirectDisplayID,
        recordHistory: Bool = true,
        isMaximize: Bool = false
    ) {
        self.windowID = windowID
        self.targetFrame = targetFrame
        self.targetDisplayID = targetDisplayID
        self.recordHistory = recordHistory
        self.isMaximize = isMaximize
    }
}

/// Generation-tagged atomic output of `SnapPlanner`, consumed identically by preview overlays & AXExecutor.
public struct PlacementPlan: Sendable, Equatable {
    public let generation: UInt64
    public let placements: [WindowPlacement]
    public let resolvedLayout: LayoutID?

    public init(generation: UInt64, placements: [WindowPlacement], resolvedLayout: LayoutID? = nil) {
        self.generation = generation
        self.placements = placements
        self.resolvedLayout = resolvedLayout
    }

    public var primaryPlacement: WindowPlacement? { placements.first }
}

/// Pure, deterministic, zero-I/O layout & tiling planner.
public enum SnapPlanner {

    /// Plan a geometric mutation for `target` window in Quartz coordinates.
    public static func plan(
        action: SnapAction,
        target: WindowDescriptor,
        displays: DisplaySnapshot,
        gap: CGFloat,
        history: WindowHistorySnapshot? = nil,
        preferredDisplayID: CGDirectDisplayID? = nil
    ) -> PlacementPlan? {
        guard let currentFrame = target.frame else { return nil }
        let sourceDisplay = (preferredDisplayID.flatMap { displays.display(withID: $0) })
            ?? target.displayID.flatMap { displays.display(withID: $0) }
            ?? displays.display(for: currentFrame)
            ?? displays.primary
        guard let display = sourceDisplay else { return nil }

        switch action {
        case .layout(let requested, let allowCycle):
            let effective = resolveCycledLayout(
                requested: requested,
                allowCycle: allowCycle,
                currentFrame: currentFrame,
                workArea: display.workArea,
                gap: gap
            )
            let dest: CGRect
            if effective == .maximizeHeight {
                let g = max(0, gap)
                dest = CGRect(
                    x: currentFrame.minX.rounded(),
                    y: (display.workArea.minY + g).rounded(),
                    width: currentFrame.width.rounded(),
                    height: max(120, display.workArea.height - g * 2).rounded()
                )
            } else {
                dest = effective.normalizedRect.resolved(in: display.workArea, gap: gap)
            }
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(
                    windowID: target.id,
                    targetFrame: dest,
                    targetDisplayID: display.id,
                    recordHistory: true,
                    isMaximize: effective == .maximize
                )],
                resolvedLayout: effective
            )

        case .custom(let norm):
            let dest = norm.resolved(in: display.workArea, gap: gap)
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: dest, targetDisplayID: display.id)]
            )

        case .moveDisplay(let dstID):
            guard let dst = displays.display(withID: dstID) else { return nil }
            let dest = ScreenGeometry.transferFrame(currentFrame, from: display, to: dst)
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: dest, targetDisplayID: dst.id)]
            )

        case .moveDisplayDirection(let dir):
            guard let dst = displays.neighbor(from: display.id, direction: dir) else { return nil }
            let dest = ScreenGeometry.transferFrame(currentFrame, from: display, to: dst)
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: dest, targetDisplayID: dst.id)]
            )

        case .moveDisplayOffset(let offset):
            guard let dst = displays.neighbor(from: display.id, offset: offset) else { return nil }
            let dest = ScreenGeometry.transferFrame(currentFrame, from: display, to: dst)
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: dest, targetDisplayID: dst.id)]
            )

        case .moveBy(let vec):
            let work = display.workArea
            let x = ScreenGeometry.clamp(currentFrame.minX + vec.dx, min: work.minX, max: work.maxX - currentFrame.width)
            let y = ScreenGeometry.clamp(currentFrame.minY + vec.dy, min: work.minY, max: work.maxY - currentFrame.height)
            let dest = CGRect(x: x.rounded(), y: y.rounded(), width: currentFrame.width, height: currentFrame.height)
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: dest, targetDisplayID: display.id, recordHistory: false)]
            )

        case .resizeBy(let edge, let delta):
            let work = display.workArea
            var rect = currentFrame
            switch edge {
            case .left:
                let newMinX = ScreenGeometry.clamp(rect.minX - delta, min: work.minX, max: rect.maxX - 240)
                rect = CGRect(x: newMinX, y: rect.minY, width: rect.maxX - newMinX, height: rect.height)
            case .right:
                let newMaxX = ScreenGeometry.clamp(rect.maxX + delta, min: rect.minX + 240, max: work.maxX)
                rect = CGRect(x: rect.minX, y: rect.minY, width: newMaxX - rect.minX, height: rect.height)
            case .top:
                let newMinY = ScreenGeometry.clamp(rect.minY - delta, min: work.minY, max: rect.maxY - 180)
                rect = CGRect(x: rect.minX, y: newMinY, width: rect.width, height: rect.maxY - newMinY)
            case .bottom:
                let newMaxY = ScreenGeometry.clamp(rect.maxY + delta, min: rect.minY + 180, max: work.maxY)
                rect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: newMaxY - rect.minY)
            }
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: rect.integral, targetDisplayID: display.id, recordHistory: false)]
            )

        case .scale(let delta):
            let work = display.workArea
            let newW = ScreenGeometry.clamp(currentFrame.width + delta * 2, min: 260, max: work.width)
            let newH = ScreenGeometry.clamp(currentFrame.height + delta * 2, min: 200, max: work.height)
            let newX = ScreenGeometry.clamp(currentFrame.midX - newW * 0.5, min: work.minX, max: work.maxX - newW)
            let newY = ScreenGeometry.clamp(currentFrame.midY - newH * 0.5, min: work.minY, max: work.maxY - newH)
            let dest = CGRect(x: newX.rounded(), y: newY.rounded(), width: newW.rounded(), height: newH.rounded())
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: dest, targetDisplayID: display.id, recordHistory: false)]
            )

        case .restore:
            guard let prev = history?.restoreFrame(for: target.id) else { return nil }
            let dst = displays.display(for: prev) ?? display
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: prev, targetDisplayID: dst.id, recordHistory: false)]
            )

        case .fillVacant(let slot):
            let dst = displays.display(withID: slot.displayID) ?? display
            let recomputed = slot.normalized.resolved(in: dst.workArea, gap: gap)
            return PlacementPlan(
                generation: displays.generation,
                placements: [WindowPlacement(windowID: target.id, targetFrame: recomputed, targetDisplayID: dst.id)]
            )

        case .reflowAfterClose(_, let remaining):
            return planReflow(remaining: remaining, display: display, gap: gap, generation: displays.generation)

        case .autoTile(let preset, let windows):
            let slots = preset.slots
            let count = min(slots.count, windows.count)
            guard count > 0 else { return nil }
            var placements: [WindowPlacement] = []
            placements.reserveCapacity(count)
            for i in 0..<count {
                let rect = slots[i].resolved(in: display.workArea, gap: gap)
                placements.append(WindowPlacement(
                    windowID: windows[i].id,
                    targetFrame: rect,
                    targetDisplayID: display.id
                ))
            }
            return PlacementPlan(generation: displays.generation, placements: placements)
        }
    }

    /// Swap the frames of two tiled windows cleanly.
    public static func planSwap(
        _ a: WindowDescriptor,
        _ b: WindowDescriptor,
        displays: DisplaySnapshot
    ) -> PlacementPlan? {
        guard let fa = a.frame, let fb = b.frame, a.id != b.id else { return nil }
        let da = displays.display(for: fb)?.id ?? displays.primaryID
        let db = displays.display(for: fa)?.id ?? displays.primaryID
        return PlacementPlan(generation: displays.generation, placements: [
            WindowPlacement(windowID: a.id, targetFrame: fb, targetDisplayID: da),
            WindowPlacement(windowID: b.id, targetFrame: fa, targetDisplayID: db),
        ])
    }

    /// Detect vacant tiling slots on `display` given currently visible tiled windows.
    /// Shared across Edge Snap, Snap Island, and TrackFlow!
    public static func vacantSlots(
        on display: DisplayInfo,
        visibleWindows: [WindowDescriptor],
        excluding targetID: WindowID? = nil,
        gap: CGFloat
    ) -> [VacantSlot] {
        let candidates: [(LayoutID, String)] = [
            (.leftHalf, "slot.leftHalf"), (.rightHalf, "slot.rightHalf"),
            (.topLeftQuarter, "slot.topLeftQuarter"), (.topRightQuarter, "slot.topRightQuarter"),
            (.bottomLeftQuarter, "slot.bottomLeftQuarter"), (.bottomRightQuarter, "slot.bottomRightQuarter"),
            (.firstThird, "slot.firstThird"), (.centerThird, "slot.centerThird"), (.lastThird, "slot.lastThird"),
        ]
        let others = visibleWindows.compactMap { w -> CGRect? in
            guard w.id != targetID, w.state.isVisible, !w.state.isMinimized, let f = w.frame else { return nil }
            let inter = f.intersection(display.workArea)
            guard !inter.isNull, inter.width * inter.height > 10_000 else { return nil }
            return f
        }
        guard !others.isEmpty else { return [] }

        var slots: [VacantSlot] = []
        for (layout, labelKey) in candidates {
            let rect = layout.normalizedRect.resolved(in: display.workArea, gap: gap)
            let slotArea = rect.width * rect.height
            guard slotArea > 0 else { continue }
            // A slot is vacant if no existing window covers >22% of its area.
            let occupied = others.contains { other in
                let inter = other.intersection(rect)
                guard !inter.isNull else { return false }
                return (inter.width * inter.height) / slotArea > 0.22
            }
            if !occupied {
                slots.append(VacantSlot(
                    id: "\(display.id)-\(layout.rawValue)",
                    displayID: display.id,
                    normalized: layout.normalizedRect,
                    resolvedFrame: rect,
                    label: L10n.text(labelKey)
                ))
            }
        }
        // Prefer larger vacant slots (halves over quarters) and prune sub-slots inside a vacant half.
        return slots.filter { slot in
            !slots.contains { bigger in
                bigger.id != slot.id
                    && bigger.resolvedFrame.width * bigger.resolvedFrame.height > slot.resolvedFrame.width * slot.resolvedFrame.height + 100
                    && bigger.resolvedFrame.insetBy(dx: -8, dy: -8).contains(slot.resolvedFrame)
            }
        }
    }

    /// Detect live vertical, horizontal, and 4-window cross-intersection seams among adjacent tiled windows.
    public static func detectSeams(
        on display: DisplayInfo,
        windows: [WindowDescriptor],
        gap: CGFloat,
        tolerance: CGFloat = 24
    ) -> [TileSeam] {
        let onScreen = windows.compactMap { w -> (WindowDescriptor, CGRect)? in
            guard w.state.isVisible, !w.state.isMinimized, !w.state.isFullscreen, let f = w.frame else { return nil }
            let inter = f.intersection(display.workArea)
            guard !inter.isNull, inter.width * inter.height > 20_000 else { return nil }
            return (w, f)
        }
        guard onScreen.count >= 2 else { return [] }

        var seams: [TileSeam] = []
        let maxGap = max(8, gap) + tolerance

        // Pairwise vertical seams (A left of B)
        var vPairs: [(WindowID, WindowID, CGFloat, ClosedRange<CGFloat>)] = []
        // Pairwise horizontal seams (A above B)
        var hPairs: [(WindowID, WindowID, CGFloat, ClosedRange<CGFloat>)] = []

        for i in 0..<onScreen.count {
            for j in (i + 1)..<onScreen.count {
                let (wa, fa) = onScreen[i]
                let (wb, fb) = onScreen[j]

                // Vertical seam check
                let overlapY0 = max(fa.minY, fb.minY)
                let overlapY1 = min(fa.maxY, fb.maxY)
                if overlapY1 - overlapY0 >= 120 {
                    let dxAB = fb.minX - fa.maxX
                    let dxBA = fa.minX - fb.maxX
                    if dxAB >= -8 && dxAB <= maxGap {
                        let sx = (fa.maxX + fb.minX) * 0.5
                        vPairs.append((wa.id, wb.id, sx, overlapY0...overlapY1))
                    } else if dxBA >= -8 && dxBA <= maxGap {
                        let sx = (fb.maxX + fa.minX) * 0.5
                        vPairs.append((wb.id, wa.id, sx, overlapY0...overlapY1))
                    }
                }

                // Horizontal seam check
                let overlapX0 = max(fa.minX, fb.minX)
                let overlapX1 = min(fa.maxX, fb.maxX)
                if overlapX1 - overlapX0 >= 120 {
                    let dyAB = fb.minY - fa.maxY
                    let dyBA = fa.minY - fb.maxY
                    if dyAB >= -8 && dyAB <= maxGap {
                        let sy = (fa.maxY + fb.minY) * 0.5
                        hPairs.append((wa.id, wb.id, sy, overlapX0...overlapX1))
                    } else if dyBA >= -8 && dyBA <= maxGap {
                        let sy = (fb.maxY + fa.minY) * 0.5
                        hPairs.append((wb.id, wa.id, sy, overlapX0...overlapX1))
                    }
                }
            }
        }

        // Merge collinear vertical seams
        var usedV = Set<Int>()
        for i in 0..<vPairs.count where !usedV.contains(i) {
            usedV.insert(i)
            var leftIDs: [WindowID] = [vPairs[i].0]
            var rightIDs: [WindowID] = [vPairs[i].1]
            var sx = vPairs[i].2
            var minY = vPairs[i].3.lowerBound
            var maxY = vPairs[i].3.upperBound
            for j in (i + 1)..<vPairs.count where !usedV.contains(j) {
                if abs(vPairs[j].2 - sx) <= tolerance {
                    usedV.insert(j)
                    if !leftIDs.contains(vPairs[j].0) { leftIDs.append(vPairs[j].0) }
                    if !rightIDs.contains(vPairs[j].1) { rightIDs.append(vPairs[j].1) }
                    sx = (sx + vPairs[j].2) * 0.5
                    minY = min(minY, vPairs[j].3.lowerBound)
                    maxY = max(maxY, vPairs[j].3.upperBound)
                }
            }
            seams.append(TileSeam(
                id: "v-\(display.id)-\(Int(sx))",
                displayID: display.id,
                kind: .vertical(x: sx, yRange: minY...maxY),
                leftOrTopWindows: leftIDs,
                rightOrBottomWindows: rightIDs
            ))
        }

        // Merge collinear horizontal seams
        var usedH = Set<Int>()
        for i in 0..<hPairs.count where !usedH.contains(i) {
            usedH.insert(i)
            var topIDs: [WindowID] = [hPairs[i].0]
            var bottomIDs: [WindowID] = [hPairs[i].1]
            var sy = hPairs[i].2
            var minX = hPairs[i].3.lowerBound
            var maxX = hPairs[i].3.upperBound
            for j in (i + 1)..<hPairs.count where !usedH.contains(j) {
                if abs(hPairs[j].2 - sy) <= tolerance {
                    usedH.insert(j)
                    if !topIDs.contains(hPairs[j].0) { topIDs.append(hPairs[j].0) }
                    if !bottomIDs.contains(hPairs[j].1) { bottomIDs.append(hPairs[j].1) }
                    sy = (sy + hPairs[j].2) * 0.5
                    minX = min(minX, hPairs[j].3.lowerBound)
                    maxX = max(maxX, hPairs[j].3.upperBound)
                }
            }
            seams.append(TileSeam(
                id: "h-\(display.id)-\(Int(sy))",
                displayID: display.id,
                kind: .horizontal(y: sy, xRange: minX...maxX),
                leftOrTopWindows: topIDs,
                rightOrBottomWindows: bottomIDs
            ))
        }

        // Detect 4-window cross intersection (where a vertical seam and horizontal seam cross)
        let vSeams = seams.filter { if case .vertical = $0.kind { return true }; return false }
        let hSeams = seams.filter { if case .horizontal = $0.kind { return true }; return false }
        for vs in vSeams {
            guard case .vertical(let x, let yRange) = vs.kind else { continue }
            for hs in hSeams {
                guard case .horizontal(let y, let xRange) = hs.kind else { continue }
                if xRange.contains(x) && yRange.contains(y) {
                    let tl = vs.leftOrTopWindows.first { hs.leftOrTopWindows.contains($0) }
                    let tr = vs.rightOrBottomWindows.first { hs.leftOrTopWindows.contains($0) }
                    let bl = vs.leftOrTopWindows.first { hs.rightOrBottomWindows.contains($0) }
                    let br = vs.rightOrBottomWindows.first { hs.rightOrBottomWindows.contains($0) }
                    if let tl, let tr, let bl, let br {
                        seams.append(TileSeam(
                            id: "x-\(display.id)-\(Int(x))-\(Int(y))",
                            displayID: display.id,
                            kind: .intersection(center: CGPoint(x: x, y: y)),
                            leftOrTopWindows: [tl, bl],
                            rightOrBottomWindows: [tr, br],
                            quadWindows: [tl, tr, bl, br]
                        ))
                    }
                }
            }
        }

        return seams
    }

    /// Compute simultaneous frame updates when dragging a 2-way or 4-way center seam divider.
    public static func planSeamResize(
        seam: TileSeam,
        delta: CGVector,
        windows: [WindowDescriptor],
        displays: DisplaySnapshot,
        gap: CGFloat,
        minPaneSize: CGFloat = 240
    ) -> PlacementPlan? {
        guard let display = displays.display(withID: seam.displayID) else { return nil }
        let work = display.workArea
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let halfGap = max(0, gap) * 0.5
        var placements: [WindowPlacement] = []

        func constrained(_ value: CGFloat, before: [WindowID], after: [WindowID], x: Bool) -> CGFloat? {
            var lower = (x ? work.minX : work.minY) + minPaneSize
            var upper = (x ? work.maxX : work.maxY) - minPaneSize
            for id in before {
                guard let f = byID[id]?.frame else { return nil }
                lower = max(lower, (x ? f.minX : f.minY) + minPaneSize + halfGap)
            }
            for id in after {
                guard let f = byID[id]?.frame else { return nil }
                upper = min(upper, (x ? f.maxX : f.maxY) - minPaneSize - halfGap)
            }
            guard lower <= upper else { return nil }
            // Round the leading edge, then clamp to preserve fractional outer edges.
            return ScreenGeometry.clamp((value - halfGap).rounded() + halfGap, min: lower, max: upper)
        }

        switch seam.kind {
        case .vertical(let seamX, _):
            guard let newX = constrained(seamX + delta.dx, before: seam.leftOrTopWindows,
                                         after: seam.rightOrBottomWindows, x: true) else { return nil }
            for id in seam.leftOrTopWindows {
                guard var f = byID[id]?.frame else { continue }
                let rightEdge = newX - halfGap
                let newW = max(minPaneSize, rightEdge - f.minX)
                f.size.width = newW
                placements.append(WindowPlacement(windowID: id, targetFrame: f, targetDisplayID: display.id))
            }
            for id in seam.rightOrBottomWindows {
                guard var f = byID[id]?.frame else { continue }
                let leftEdge = newX + halfGap
                let newW = max(minPaneSize, f.maxX - leftEdge)
                f.origin.x = leftEdge
                f.size.width = newW
                placements.append(WindowPlacement(windowID: id, targetFrame: f, targetDisplayID: display.id))
            }

        case .horizontal(let seamY, _):
            guard let newY = constrained(seamY + delta.dy, before: seam.leftOrTopWindows,
                                         after: seam.rightOrBottomWindows, x: false) else { return nil }
            for id in seam.leftOrTopWindows {
                guard var f = byID[id]?.frame else { continue }
                let bottomEdge = newY - halfGap
                f.size.height = max(minPaneSize, bottomEdge - f.minY)
                placements.append(WindowPlacement(windowID: id, targetFrame: f, targetDisplayID: display.id))
            }
            for id in seam.rightOrBottomWindows {
                guard var f = byID[id]?.frame else { continue }
                let topEdge = newY + halfGap
                let newH = max(minPaneSize, f.maxY - topEdge)
                f.origin.y = topEdge
                f.size.height = newH
                placements.append(WindowPlacement(windowID: id, targetFrame: f, targetDisplayID: display.id))
            }

        case .intersection(let center):
            guard seam.quadWindows.count == 4 else { return nil }
            let ids = seam.quadWindows
            guard let newX = constrained(center.x + delta.dx, before: [ids[0], ids[2]],
                                         after: [ids[1], ids[3]], x: true) else { return nil }
            guard let newY = constrained(center.y + delta.dy, before: [ids[0], ids[1]],
                                         after: [ids[2], ids[3]], x: false) else { return nil }
            let leftR = newX - halfGap
            let rightL = newX + halfGap
            let topB = newY - halfGap
            let botT = newY + halfGap

            if var f = byID[ids[0]]?.frame {
                f.size.width = max(minPaneSize, leftR - f.minX)
                f.size.height = max(minPaneSize, topB - f.minY)
                placements.append(WindowPlacement(windowID: ids[0], targetFrame: f, targetDisplayID: display.id))
            }
            if var f = byID[ids[1]]?.frame {
                let r = f.maxX
                f.origin.x = rightL
                f.size.width = max(minPaneSize, r - rightL)
                f.size.height = max(minPaneSize, topB - f.minY)
                placements.append(WindowPlacement(windowID: ids[1], targetFrame: f, targetDisplayID: display.id))
            }
            if var f = byID[ids[2]]?.frame {
                let b = f.maxY
                f.size.width = max(minPaneSize, leftR - f.minX)
                f.origin.y = botT
                f.size.height = max(minPaneSize, b - botT)
                placements.append(WindowPlacement(windowID: ids[2], targetFrame: f, targetDisplayID: display.id))
            }
            if var f = byID[ids[3]]?.frame {
                let r = f.maxX; let b = f.maxY
                f.origin.x = rightL
                f.origin.y = botT
                f.size.width = max(minPaneSize, r - rightL)
                f.size.height = max(minPaneSize, b - botT)
                placements.append(WindowPlacement(windowID: ids[3], targetFrame: f, targetDisplayID: display.id))
            }
        }

        return placements.isEmpty ? nil : PlacementPlan(generation: displays.generation, placements: placements)
    }

    /// Smart reflow after a tiled window is confirmed closed (2->1 full, 3->2 col, 4-quad->master+stack).
    public static func planReflow(
        remaining: [WindowDescriptor],
        display: DisplayInfo,
        gap: CGFloat,
        generation: UInt64,
        preferMasterAndStackForThree: Bool = true
    ) -> PlacementPlan? {
        let active = remaining.filter { $0.state.isVisible && !$0.state.isMinimized && !$0.state.isFullscreen }
        guard !active.isEmpty else { return nil }
        let slots: [NormalizedRect]
        switch active.count {
        case 1:  slots = [LayoutID.maximize.normalizedRect]
        case 2:  slots = AutoTilePreset.twoColumns.slots
        case 3:  slots = preferMasterAndStackForThree ? AutoTilePreset.masterAndStack.slots : AutoTilePreset.threeColumns.slots
        default: slots = AutoTilePreset.quadGrid.slots
        }
        let count = min(active.count, slots.count)
        let placements = (0..<count).map { i in
            WindowPlacement(
                windowID: active[i].id,
                targetFrame: slots[i].resolved(in: display.workArea, gap: gap),
                targetDisplayID: display.id
            )
        }
        return PlacementPlan(generation: generation, placements: placements)
    }

    private static func resolveCycledLayout(
        requested: LayoutID,
        allowCycle: Bool,
        currentFrame: CGRect,
        workArea: CGRect,
        gap: CGFloat
    ) -> LayoutID {
        guard allowCycle else { return requested }
        let chain = requested.cycleSequence
        guard chain.count > 1 else { return requested }
        for (idx, candidate) in chain.enumerated() {
            if candidate.normalizedRect.matches(frame: currentFrame, in: workArea, gap: gap) {
                return chain[(idx + 1) % chain.count]
            }
        }
        return requested
    }
}

import CoreGraphics
import Foundation

/// Immutable snapshot of restore frames for pure planner consumption.
public struct WindowHistorySnapshot: Sendable {
    private let preSnapFrames: [WindowID: CGRect]

    public init(preSnapFrames: [WindowID: CGRect] = [:]) {
        self.preSnapFrames = preSnapFrames
    }

    public func restoreFrame(for id: WindowID) -> CGRect? {
        preSnapFrames[id]
    }
}

/// Manages per-window pre-snap restore history, 1-second maximize Esc-undo,
/// Aero Shake hidden-app stack, and Hide-All toggle-restore stacking order.
public struct WindowHistory: Sendable {
    public struct MaximizeUndoEntry: Sendable, Equatable {
        public let id: UInt64
        public let windowID: WindowID
        public let previousFrame: CGRect
        public let committedAt: TimeInterval
        public let deadline: TimeInterval
    }

    private var preSnap: [WindowID: CGRect] = [:]
    private var lastSnappedFrame: [WindowID: CGRect] = [:]
    private var lruOrder: [WindowID] = []
    private let maxEntries: Int
    private var nextUndoID: UInt64 = 0

    public private(set) var maximizeUndo: MaximizeUndoEntry?
    public private(set) var aeroShakeHiddenApps: [AppInstanceID] = []
    public private(set) var hideAllStack: [AppInstanceID] = []

    public init(maxEntries: Int = 128) {
        self.maxEntries = max(16, maxEntries)
    }

    public var snapshot: WindowHistorySnapshot {
        WindowHistorySnapshot(preSnapFrames: preSnap)
    }

    /// A divider drag starts a new restore point, even for previously snapped windows.
    public mutating func beginDividerResize(_ plan: PlacementPlan, windows: [WindowDescriptor]) {
        for placement in plan.placements {
            let id = placement.windowID
            guard let frame = windows.first(where: { $0.id == id })?.frame else { continue }
            preSnap[id] = frame
            touchLRU(id)
            if maximizeUndo?.windowID == id { maximizeUndo = nil }
        }
    }

    public mutating func recordDrag(windowID: WindowID, previousFrame: CGRect) {
        preSnap[windowID] = previousFrame
        lastSnappedFrame.removeValue(forKey: windowID)
        if maximizeUndo?.windowID == windowID { maximizeUndo = nil }
        touchLRU(windowID)
    }

    /// Record a window's pre-snap frame ONLY after a verified snap write.
    /// Preserves the original unsnapped frame across consecutive snaps (e.g., Left -> Right -> Maximize).
    public mutating func recordVerifiedSnap(
        windowID: WindowID,
        previousFrame: CGRect,
        appliedFrame: CGRect,
        isMaximize: Bool,
        now: TimeInterval,
        undoWindowSeconds: TimeInterval = 1.0
    ) {
        if preSnap[windowID] == nil {
            preSnap[windowID] = previousFrame
            touchLRU(windowID)
        }
        lastSnappedFrame[windowID] = appliedFrame
        if isMaximize {
            nextUndoID &+= 1
            maximizeUndo = MaximizeUndoEntry(
                id: nextUndoID,
                windowID: windowID,
                previousFrame: preSnap[windowID] ?? previousFrame,
                committedAt: now,
                deadline: now + undoWindowSeconds
            )
        }
    }

    /// Returns true if `windowID` currently sits at its last snapped size (eligible for Unsnap-on-Drag).
    public func isWindowSnapped(_ windowID: WindowID, currentSize: CGSize, tolerance: CGFloat = 14) -> Bool {
        guard let snapped = lastSnappedFrame[windowID] else { return false }
        return abs(snapped.width - currentSize.width) <= tolerance
            && abs(snapped.height - currentSize.height) <= tolerance
    }

    /// Pop and return the pre-snap frame (used by Unsnap shortcut or Unsnap-on-Drag).
    public mutating func popRestoreFrame(for windowID: WindowID) -> CGRect? {
        lastSnappedFrame.removeValue(forKey: windowID)
        lruOrder.removeAll { $0 == windowID }
        return preSnap.removeValue(forKey: windowID)
    }

    /// Returns the undo frame only if `eventTimestamp` falls inside `[committedAt, deadline]` and matches `undoID` (if provided).
    public mutating func consumeMaximizeUndo(now eventTimestamp: TimeInterval, undoID: UInt64? = nil) -> (WindowID, CGRect)? {
        guard let entry = maximizeUndo else { return nil }
        if let undoID, entry.id != undoID { return nil }
        guard eventTimestamp >= entry.committedAt && eventTimestamp <= entry.deadline else {
            if eventTimestamp > entry.deadline { maximizeUndo = nil }
            return nil
        }
        maximizeUndo = nil
        lastSnappedFrame.removeValue(forKey: entry.windowID)
        return (entry.windowID, entry.previousFrame)
    }

    public mutating func clearMaximizeUndo() {
        maximizeUndo = nil
    }

    public mutating func setAeroShakeHidden(_ apps: [AppInstanceID]) {
        aeroShakeHiddenApps = apps
    }

    public mutating func popAeroShakeHidden() -> [AppInstanceID] {
        let out = aeroShakeHiddenApps
        aeroShakeHiddenApps.removeAll(keepingCapacity: true)
        return out
    }

    public mutating func setHideAllStack(_ appsInStackingOrder: [AppInstanceID]) {
        hideAllStack = appsInStackingOrder
    }

    public mutating func popHideAllStack() -> [AppInstanceID] {
        let out = hideAllStack
        hideAllStack.removeAll(keepingCapacity: true)
        return out
    }

    private mutating func touchLRU(_ id: WindowID) {
        lruOrder.removeAll { $0 == id }
        lruOrder.append(id)
        while lruOrder.count > maxEntries {
            let evicted = lruOrder.removeFirst()
            preSnap.removeValue(forKey: evicted)
            lastSnappedFrame.removeValue(forKey: evicted)
        }
    }
}

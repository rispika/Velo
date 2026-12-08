import CoreGraphics
import Foundation

/// macOS settings required for Dock Lock.
public struct DockLockPrerequisites: Sendable, Equatable {
    public var dockAtBottom: Bool
    public var autoHideDisabled: Bool
    public var separateSpacesEnabled: Bool

    public init(dockAtBottom: Bool, autoHideDisabled: Bool, separateSpacesEnabled: Bool) {
        self.dockAtBottom = dockAtBottom
        self.autoHideDisabled = autoHideDisabled
        self.separateSpacesEnabled = separateSpacesEnabled
    }

    public var isSatisfied: Bool {
        dockAtBottom && autoHideDisabled && separateSpacesEnabled
    }

    public var missingDescriptions: [String] {
        var out: [String] = []
        if !dockAtBottom { out.append(L10n.text("dock.lock.moveToBottom")) }
        if !autoHideDisabled { out.append(L10n.text("dock.lock.disableAutoHide")) }
        if !separateSpacesEnabled { out.append(L10n.text("dock.lock.enableSpacesWithLogout")) }
        return out
    }
}

/// Precomputed exposed bottom reveal strip on a non-target display (fixed-size, tap-safe).
public struct DockRevealGuard: Sendable, Equatable {
    public let displayID: CGDirectDisplayID
    public let minX: CGFloat
    public let maxX: CGFloat
    /// Quartz Y where the reveal danger zone begins (bounds.maxY - stripHeight).
    public let triggerY: CGFloat
    /// Physical bottom Y of the display.
    public let bottomY: CGFloat
    /// Inward clamped Y when blocking Dock reveal.
    public let clampY: CGFloat

    public init(
        displayID: CGDirectDisplayID,
        minX: CGFloat,
        maxX: CGFloat,
        triggerY: CGFloat,
        bottomY: CGFloat,
        clampY: CGFloat
    ) {
        self.displayID = displayID
        self.minX = minX
        self.maxX = maxX
        self.triggerY = triggerY
        self.bottomY = bottomY
        self.clampY = clampY
    }
}

/// Pure, zero-allocation Dock Lock reveal-edge clamp policy with hysteresis.
public enum DockLockPolicy {
    public static let defaultRevealStripHeight: CGFloat = 6
    public static let defaultInwardOffset: CGFloat = 8
    public static let defaultHysteresis: CGFloat = 14

    /// Precompute reveal guards for all non-target displays in `snapshot`.
    /// Automatically excludes segments where another display sits directly below.
    public static func buildGuards(
        snapshot: DisplaySnapshot,
        lockedDisplayUUID: String?,
        enabled: Bool,
        prerequisitesMet: Bool,
        suspendedForFullscreen: Bool
    ) -> [DockRevealGuard] {
        guard enabled, prerequisitesMet, !suspendedForFullscreen,
              snapshot.displays.count > 1 else {
            return []
        }
        let target: DisplayInfo? = if let targetUUID = lockedDisplayUUID {
            snapshot.display(withUUID: targetUUID)
        } else {
            snapshot.primary
        }
        guard let target else { return [] }

        var guards: [DockRevealGuard] = []
        for d in snapshot.displays where d.id != target.id {
            // Find any display directly below `d` so we don't block legitimate inter-display vertical crossing.
            let below = snapshot.displays.filter { other in
                other.id != d.id && abs(other.bounds.minY - d.bounds.maxY) <= 2
            }
            if below.isEmpty {
                guards.append(DockRevealGuard(
                    displayID: d.id,
                    minX: d.bounds.minX,
                    maxX: d.bounds.maxX,
                    triggerY: d.bounds.maxY - defaultRevealStripHeight,
                    bottomY: d.bounds.maxY,
                    clampY: d.bounds.maxY - defaultInwardOffset
                ))
            } else {
                // Partition [d.minX, d.maxX] excluding horizontal intervals covered by displays below.
                let sortedBelow = below.sorted { $0.bounds.minX < $1.bounds.minX }
                var cursorX = d.bounds.minX
                for b in sortedBelow {
                    if b.bounds.minX > cursorX + 1 {
                        guards.append(DockRevealGuard(
                            displayID: d.id,
                            minX: cursorX,
                            maxX: min(b.bounds.minX, d.bounds.maxX),
                            triggerY: d.bounds.maxY - defaultRevealStripHeight,
                            bottomY: d.bounds.maxY,
                            clampY: d.bounds.maxY - defaultInwardOffset
                        ))
                    }
                    cursorX = max(cursorX, b.bounds.maxX)
                }
                if cursorX < d.bounds.maxX - 1 {
                    guards.append(DockRevealGuard(
                        displayID: d.id,
                        minX: cursorX,
                        maxX: d.bounds.maxX,
                        triggerY: d.bounds.maxY - defaultRevealStripHeight,
                        bottomY: d.bounds.maxY,
                        clampY: d.bounds.maxY - defaultInwardOffset
                    ))
                }
            }
        }
        return guards
    }

    /// Evaluate proposed Quartz pointer motion against `guards`.
    /// Preserves horizontal travel and only clamps downward motion pushing into an exposed reveal strip.
    @inline(__always)
    public static func evaluate(
        previous: CGPoint?,
        proposed: CGPoint,
        guards: [DockRevealGuard],
        isClamping: inout Bool
    ) -> CGPoint? {
        guard !guards.isEmpty else {
            isClamping = false
            return nil
        }

        for g in guards {
            guard proposed.x >= g.minX && proposed.x <= g.maxX else { continue }
            guard proposed.y >= g.triggerY - defaultHysteresis && proposed.y <= g.bottomY + 4 else { continue }

            let movingDown = previous.map { proposed.y >= $0.y } ?? true
            if isClamping {
                // Release clamp once pointer pulls back upward past hysteresis band.
                if proposed.y < g.clampY - defaultHysteresis {
                    isClamping = false
                    return nil
                }
                if proposed.y > g.clampY {
                    return CGPoint(x: proposed.x, y: g.clampY)
                }
                return nil
            } else if movingDown && proposed.y >= g.triggerY {
                isClamping = true
                return CGPoint(x: proposed.x, y: g.clampY)
            }
        }

        isClamping = false
        return nil
    }
}

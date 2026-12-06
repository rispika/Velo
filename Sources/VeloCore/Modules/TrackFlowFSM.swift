import CoreGraphics
import Foundation

/// Action selectable inside TrackFlow's multi-tier trackpad HUD.
public enum TrackFlowSelection: Sendable, Equatable {
    case none
    case layout(LayoutID)
    case vacantSlot(index: Int)
    case minimize
    case toggleFullscreen
    case nextDisplay
    case previousDisplay
    case closeWindowStage      // Pinch stage 1: armed to close window (spread steps back)
    case quitAppStage          // Pinch stage 2: armed to quit app (spread steps back to close)
}

/// Phase of a TrackFlow gesture session.
public enum TrackFlowPhase: Sendable, Equatable {
    case idle
    case active(tier: Int, selection: TrackFlowSelection)
    case committed(TrackFlowSelection)
    case cancelled
}

/// Output effects returned by the pure `TrackFlowFSM` for the App adapter to render/execute.
public enum TrackFlowEffect: Sendable, Equatable {
    case showHUD(tier: Int, selection: TrackFlowSelection)
    case updateHUD(tier: Int, selection: TrackFlowSelection, haptic: Bool)
    case hideHUD
    case commit(TrackFlowSelection)
}

/// Pure, deterministic finite state machine for TrackFlow gestures.
/// Supports:
/// - Directional swipe sequences that can change selection freely before finger lift
/// - Tier expansion on continued swipe (Tier 1: Halves/Maximize/Minimize -> Tier 2: Thirds/Quarters -> Tier 3: Display/Vacant)
/// - Straight-down swipe -> Minimize; Spread (magnify > 0) -> Toggle Native Fullscreen
/// - Staged Pinch (magnify < 0): Stage 1 = Close Window, Stage 2 = Quit App; spreading steps back cleanly before commit
/// - ~1.5s dwell confirmation on held selection
/// - Esc to cancel active gesture, OR Esc within 1.0s of maximize to undo
/// - Phase-less scroll wheel idle debounce (commit after idle timeout)
public struct TrackFlowFSM: Sendable {
    public var activationThreshold: CGFloat = 24
    public var tier2Threshold: CGFloat = 110
    public var tier3Threshold: CGFloat = 210
    public var pinchCloseThreshold: CGFloat = -0.18
    public var pinchQuitThreshold: CGFloat = -0.42
    public var spreadFullscreenThreshold: CGFloat = 0.22
    public var dwellConfirmSeconds: TimeInterval = 1.5
    public var wheelIdleCommitSeconds: TimeInterval = 0.26

    public private(set) var phase: TrackFlowPhase = .idle
    public private(set) var cumulativeDelta: CGVector = .zero
    public private(set) var cumulativeMagnification: CGFloat = 0
    public private(set) var lastSelectionChangeTime: TimeInterval = 0
    public private(set) var lastScrollSampleTime: TimeInterval = 0
    public private(set) var isPhaseLessWheel: Bool = false
    public private(set) var hasVacantSlots: Bool = false

    public init() {}

    public mutating func reset() {
        phase = .idle
        cumulativeDelta = .zero
        cumulativeMagnification = 0
        isPhaseLessWheel = false
    }

    /// Begin a new gesture session after titlebar hit eligibility is verified.
    public mutating func beginSession(now: TimeInterval, hasVacantSlots: Bool, phaseLessWheel: Bool) -> [TrackFlowEffect] {
        reset()
        self.hasVacantSlots = hasVacantSlots
        self.isPhaseLessWheel = phaseLessWheel
        self.lastSelectionChangeTime = now
        self.lastScrollSampleTime = now
        self.phase = .active(tier: 1, selection: .none)
        return [.showHUD(tier: 1, selection: .none)]
    }

    /// Process a physical scroll delta (ignore momentum events before calling).
    public mutating func handleScroll(dx: CGFloat, dy: CGFloat, now: TimeInterval) -> [TrackFlowEffect] {
        guard case .active(let prevTier, let prevSel) = phase else { return [] }
        cumulativeDelta.dx += dx
        cumulativeDelta.dy += dy
        lastScrollSampleTime = now

        let mag = hypot(cumulativeDelta.dx, cumulativeDelta.dy)
        guard mag >= activationThreshold else {
            return []
        }

        let tier: Int
        if mag >= tier3Threshold {
            tier = 3
        } else if mag >= tier2Threshold {
            tier = 2
        } else {
            tier = 1
        }

        let selection = resolveDirectionalSelection(dx: cumulativeDelta.dx, dy: cumulativeDelta.dy, tier: tier)
        if selection != prevSel || tier != prevTier {
            lastSelectionChangeTime = now
            phase = .active(tier: tier, selection: selection)
            return [.updateHUD(tier: tier, selection: selection, haptic: selection != prevSel)]
        }
        return []
    }

    /// Process a trackpad magnify/pinch delta (negative = pinch inward, positive = spread outward).
    public mutating func handleMagnify(delta: CGFloat, now: TimeInterval) -> [TrackFlowEffect] {
        guard case .active(let tier, let prevSel) = phase else { return [] }
        cumulativeMagnification += delta
        lastScrollSampleTime = now

        let nextSel: TrackFlowSelection
        if cumulativeMagnification <= pinchQuitThreshold {
            nextSel = .quitAppStage
        } else if cumulativeMagnification <= pinchCloseThreshold {
            nextSel = .closeWindowStage
        } else if cumulativeMagnification >= spreadFullscreenThreshold {
            nextSel = .toggleFullscreen
        } else {
            // Spreading back from quit -> close -> none steps back cleanly without committing!
            nextSel = .none
        }

        if nextSel != prevSel {
            lastSelectionChangeTime = now
            phase = .active(tier: tier, selection: nextSel)
            return [.updateHUD(tier: tier, selection: nextSel, haptic: true)]
        }
        return []
    }

    /// Periodic tick (e.g. 10Hz while active) to check 1.5s dwell confirmation or phase-less wheel idle commit.
    public mutating func tick(now: TimeInterval) -> [TrackFlowEffect] {
        guard case .active(_, let sel) = phase else { return [] }

        // Phase-less wheel idle timeout ends the session even on sub-threshold (empty) selection!
        if isPhaseLessWheel && (now - lastScrollSampleTime) >= wheelIdleCommitSeconds {
            return endSession()
        }

        guard sel != .none else { return [] }

        // Dwell confirm (~1.5s holding steady on a non-destructive selection)
        if sel != .closeWindowStage && sel != .quitAppStage,
           (now - lastSelectionChangeTime) >= dwellConfirmSeconds {
            phase = .committed(sel)
            return [.hideHUD, .commit(sel)]
        }
        return []
    }

    /// Commit on physical gesture end (fingers lifted).
    public mutating func endSession() -> [TrackFlowEffect] {
        switch phase {
        case .active(_, let sel) where sel != .none:
            phase = .committed(sel)
            return [.hideHUD, .commit(sel)]
        case .active:
            phase = .cancelled
            return [.hideHUD]
        default:
            return []
        }
    }

    /// Cancel active session (e.g., Esc pressed or system gesture cancelled).
    public mutating func cancelSession() -> [TrackFlowEffect] {
        switch phase {
        case .active:
            phase = .cancelled
            return [.hideHUD]
        default:
            return []
        }
    }

    /// Resolve direction vector + expansion tier into a layout/command selection.
    /// Direction convention: natural finger movement vector (`dx > 0` right, `dy < 0` up, `dy > 0` down).
    private func resolveDirectionalSelection(dx: CGFloat, dy: CGFloat, tier: Int) -> TrackFlowSelection {
        let angle = atan2(dy, dx) // radians, 0 = right, -pi/2 = up, +pi/2 = down, +-pi = left
        let deg = angle * 180 / .pi

        // Octant classification (45-degree wedges centered on cardinal & diagonal directions)
        let isRight      = deg >= -22.5 && deg < 22.5
        let isDownRight  = deg >= 22.5 && deg < 67.5
        let isDown       = deg >= 67.5 && deg < 112.5
        let isDownLeft   = deg >= 112.5 && deg < 157.5
        let isLeft       = deg >= 157.5 || deg < -157.5
        let isUpLeft     = deg >= -157.5 && deg < -112.5
        let isUp         = deg >= -112.5 && deg < -67.5
        let isUpRight    = deg >= -67.5 && deg < -22.5

        switch tier {
        case 1:
            if isLeft      { return .layout(.leftHalf) }
            if isRight     { return .layout(.rightHalf) }
            if isUp        { return .layout(.maximize) }
            if isDown      { return .minimize }
            if isUpLeft    { return .layout(.topLeftQuarter) }
            if isUpRight   { return .layout(.topRightQuarter) }
            if isDownLeft  { return .layout(.bottomLeftQuarter) }
            if isDownRight { return .layout(.bottomRightQuarter) }
            return .none

        case 2:
            if isLeft      { return .layout(.firstTwoThirds) }
            if isRight     { return .layout(.lastTwoThirds) }
            if isUp        { return .layout(.centerHalf) }
            if isDown      { return .layout(.center) }
            if isUpLeft    { return .layout(.firstThird) }
            if isUpRight   { return .layout(.lastThird) }
            if isDownLeft  { return .layout(.topHalf) }
            if isDownRight { return .layout(.bottomHalf) }
            return .none

        default: // tier 3: displays & vacant slot fill
            if isLeft      { return .previousDisplay }
            if isRight     { return .nextDisplay }
            if isUp        { return hasVacantSlots ? .vacantSlot(index: 0) : .layout(.almostMaximize) }
            if isDown      { return .layout(.centerThird) }
            if isUpLeft    { return .layout(.topLeftSixth) }
            if isUpRight   { return .layout(.topRightSixth) }
            if isDownLeft  { return .layout(.bottomLeftSixth) }
            if isDownRight { return .layout(.bottomRightSixth) }
            return .none
        }
    }
}

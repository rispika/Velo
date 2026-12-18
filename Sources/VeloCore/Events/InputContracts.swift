import CoreGraphics
import Foundation

public enum InputEventKind: UInt8, Sendable, Equatable {
    case mouseMoved
    case leftMouseDown
    case leftMouseDragged
    case leftMouseUp
    case otherMouseDown
    case scrollWheel
    case keyDown
    case keyUp
    case flagsChanged
}

public struct InputModifiers: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let command = InputModifiers(rawValue: 1 << 0)
    public static let shift   = InputModifiers(rawValue: 1 << 1)
    public static let option  = InputModifiers(rawValue: 1 << 2)
    public static let control = InputModifiers(rawValue: 1 << 3)
}

public enum ScrollPhase: UInt8, Sendable, Equatable {
    case none = 0
    case mayBegin = 1
    case began = 2
    case changed = 3
    case ended = 4
    case cancelled = 5
}

/// Pure, fixed-size value representation of a CGEvent (only `EventHub` touches `CGEvent`).
public struct InputSample: Sendable, Equatable {
    public let timestamp: TimeInterval
    public let kind: InputEventKind
    public let location: CGPoint
    public let deltaX: CGFloat
    public let deltaY: CGFloat
    public let keyCode: UInt16
    public let buttonNumber: Int32
    public let modifiers: InputModifiers
    public let isAutoRepeat: Bool
    public let scrollPhase: ScrollPhase
    public let momentumPhase: ScrollPhase
    public let isContinuousScroll: Bool

    public init(
        timestamp: TimeInterval,
        kind: InputEventKind,
        location: CGPoint = .zero,
        deltaX: CGFloat = 0,
        deltaY: CGFloat = 0,
        keyCode: UInt16 = 0,
        buttonNumber: Int32 = 0,
        modifiers: InputModifiers = [],
        isAutoRepeat: Bool = false,
        scrollPhase: ScrollPhase = .none,
        momentumPhase: ScrollPhase = .none,
        isContinuousScroll: Bool = false
    ) {
        self.timestamp = timestamp
        self.kind = kind
        self.location = location
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.keyCode = keyCode
        self.buttonNumber = buttonNumber
        self.modifiers = modifiers
        self.isAutoRepeat = isAutoRepeat
        self.scrollPhase = scrollPhase
        self.momentumPhase = momentumPhase
        self.isContinuousScroll = isContinuousScroll
    }
}

/// Generation-tagged policy snapshot published by MainActor into TripleBuffer for lock-free tap reads.
public struct TapPolicy: Sendable, Equatable {
    public var generation: UInt64
    public var safeModeEnabled: Bool
    public var isReady: Bool
    public var isRecordingShortcut: Bool
    /// Master switch for multi-display / perspective Carbon shortcuts.
    /// When false no display shortcuts are registered and the tap path stays transparent.
    public var displayShortcutsEnabled = true
    public var edgeSnapEnabled: Bool
    public var snapIslandEnabled: Bool
    public var aeroShakeEnabled: Bool
    public var trackFlowRequiresOption = false
    public var trackFlowSessionActive = false
    public var trackFlowEnabled: Bool
    public var dockPreviewEnabled: Bool
    public var flickDockEnabled: Bool
    public var dockLockEnabled: Bool
    public var ringKey = RingKey.off
    public var moveChord: InputModifiers = []
    public var resizeChord: InputModifiers = []
    public var switcherTrigger: InputModifiers = .command
    public var commandTabPlusEnabled: Bool
    /// Number of currently navigable Cmd-Tab windows (0..9) paired with its dedicated navigation epoch
    /// so unrelated policy publications can never satisfy a pending app-switch epoch!
    public var cmdTabWindowCount: Int
    public var cmdTabWindowCountEpoch: UInt64
    public var missionControlProEnabled: Bool
    public var missionControlActive: Bool
    public var missionControlHasVerifiedTarget: Bool
    public var missionControlCloseButtonRect: CGRect
    public var missionControlCloseButtonToken: UInt64
    /// Quartz rect of the currently eligible window titlebar (`.zero` if none).
    public var trackFlowTitlebarRect: CGRect
    /// Quartz rect of the visible Dock Preview panel (`.zero` if hidden).
    public var dockPreviewPanelRect: CGRect
    /// Quartz rect of the visible Split Divider handle (`.zero` if hidden).
    public var splitDividerHotRect: CGRect
    /// Verified maximize Esc-undo window bounds (id == 0 means inactive).
    public var maximizeUndoID: UInt64
    public var maximizeUndoCommittedAt: TimeInterval
    public var maximizeUndoDeadline: TimeInterval
    public var dockRevealGuards: [DockRevealGuard]
    public var dockHoverBounds: [CGRect]

    public init(
        generation: UInt64 = 0,
        isReady: Bool = true,
        safeModeEnabled: Bool = false,
        isRecordingShortcut: Bool = false,
        displayShortcutsEnabled: Bool = true,
        edgeSnapEnabled: Bool = true,
        snapIslandEnabled: Bool = true,
        aeroShakeEnabled: Bool = true,
        trackFlowEnabled: Bool = true,
        trackFlowSessionActive: Bool = false,
        trackFlowRequiresOption: Bool = false,
        dockPreviewEnabled: Bool = true,
        flickDockEnabled: Bool = true,
        dockLockEnabled: Bool = false,
        commandTabPlusEnabled: Bool = true,
        cmdTabWindowCount: Int = 0,
        cmdTabWindowCountEpoch: UInt64 = 0,
        missionControlProEnabled: Bool = true,
        missionControlActive: Bool = false,
        missionControlHasVerifiedTarget: Bool = false,
        missionControlCloseButtonRect: CGRect = .zero,
        missionControlCloseButtonToken: UInt64 = 0,
        trackFlowTitlebarRect: CGRect = .zero,
        dockPreviewPanelRect: CGRect = .zero,
        splitDividerHotRect: CGRect = .zero,
        maximizeUndoID: UInt64 = 0,
        maximizeUndoCommittedAt: TimeInterval = 0,
        maximizeUndoDeadline: TimeInterval = 0,
        dockRevealGuards: [DockRevealGuard] = [],
        dockHoverBounds: [CGRect] = []
    ) {
        self.generation = generation
        self.safeModeEnabled = safeModeEnabled
        self.isReady = isReady
        self.isRecordingShortcut = isRecordingShortcut
        self.displayShortcutsEnabled = displayShortcutsEnabled
        self.edgeSnapEnabled = edgeSnapEnabled
        self.snapIslandEnabled = snapIslandEnabled
        self.aeroShakeEnabled = aeroShakeEnabled
        self.trackFlowEnabled = trackFlowEnabled
        self.trackFlowSessionActive = trackFlowSessionActive
        self.trackFlowRequiresOption = trackFlowRequiresOption
        self.dockPreviewEnabled = dockPreviewEnabled
        self.flickDockEnabled = flickDockEnabled
        self.dockLockEnabled = dockLockEnabled
        self.commandTabPlusEnabled = commandTabPlusEnabled
        self.cmdTabWindowCount = cmdTabWindowCount
        self.cmdTabWindowCountEpoch = cmdTabWindowCountEpoch
        self.missionControlProEnabled = missionControlProEnabled
        self.missionControlActive = missionControlActive
        self.missionControlHasVerifiedTarget = missionControlHasVerifiedTarget
        self.missionControlCloseButtonRect = missionControlCloseButtonRect
        self.missionControlCloseButtonToken = missionControlCloseButtonToken
        self.trackFlowTitlebarRect = trackFlowTitlebarRect
        self.dockPreviewPanelRect = dockPreviewPanelRect
        self.splitDividerHotRect = splitDividerHotRect
        self.maximizeUndoID = maximizeUndoID
        self.maximizeUndoCommittedAt = maximizeUndoCommittedAt
        self.maximizeUndoDeadline = maximizeUndoDeadline
        self.dockRevealGuards = dockRevealGuards
        self.dockHoverBounds = dockHoverBounds
    }
}

/// Ordered value intents pushed from the tap thread to MainActor via lock-free SPSC ring.
public enum TapIntent: Sendable, Equatable {
    case ringBegin(CGPoint, UInt64)
    case ringEnd(CGPoint?, UInt64)
    case modifierBegin(ModifierDrag, TimeInterval, UInt64)
    case modifierEnd(CGPoint, UInt64)
    case modifierCancel(UInt64)
    case cmdTabSearch(UInt16, UInt64)
    case mouseDown(location: CGPoint, modifiers: InputModifiers, timestamp: TimeInterval, generation: UInt64)
    case mouseUp(location: CGPoint, timestamp: TimeInterval, generation: UInt64, dockPress: DockClickToggle.LeftPress? = nil)
    case middleClick(location: CGPoint, timestamp: TimeInterval, generation: UInt64)
    case dockHover(location: CGPoint, timestamp: TimeInterval, generation: UInt64)
    case dockHoverExit(generation: UInt64)
    case dockPreviewScroll(deltaY: CGFloat, location: CGPoint, generation: UInt64)
    case aeroShakeTriggered(timestamp: TimeInterval, generation: UInt64)

    // Exclusive Split Divider drag ownership (prevents collision with DragSnap)
    case splitDividerMouseDown(location: CGPoint, timestamp: TimeInterval, generation: UInt64)
    case splitDividerMouseUp(location: CGPoint, didMove: Bool, timestamp: TimeInterval, generation: UInt64)

    // Cmd-Tab Plus
    case cmdTabOpen(reverse: Bool, sameApp: Bool, navEpoch: UInt64, generation: UInt64)
    case cmdTabStep(reverse: Bool, sameApp: Bool, navEpoch: UInt64, generation: UInt64)
    case cmdTabArrow(CardinalDirection, navEpoch: UInt64, generation: UInt64)
    case cmdTabNumber(Int, generation: UInt64)
    case cmdTabAction(CmdTabKeyAction, generation: UInt64)
    case cmdTabCommit(generation: UInt64)
    case cmdTabCancel(generation: UInt64)

    // TrackFlow
    case trackFlowBegin(location: CGPoint, phaseLessWheel: Bool, timestamp: TimeInterval, generation: UInt64)
    case trackFlowScroll(dx: CGFloat, dy: CGFloat, timestamp: TimeInterval, generation: UInt64)
    case trackFlowEnd(timestamp: TimeInterval, generation: UInt64)
    case trackFlowCancel(generation: UInt64)
    case maximizeUndoRequested(undoID: UInt64, timestamp: TimeInterval, generation: UInt64)

    // Mission Control Pro
    case missionControlCloseButton(location: CGPoint, targetToken: UInt64)
    case missionControlCloseShortcut(location: CGPoint, quitApp: Bool, generation: UInt64)

    // Watchdog / Tap health
    case tapDisabledReset(generation: UInt64)
}

public enum CmdTabKeyAction: UInt8, Sendable, Equatable {
    case closeWindow
    case quitApp
    case hideApp
}

/// Coalesced latest motion sample written to a separate TripleBuffer so drag/hover never overflows the intent ring.
public struct CoalescedMotion: Sendable, Equatable {
    public var generation: UInt64
    public var location: CGPoint
    public var timestamp: TimeInterval
    public var modifierStart: TimeInterval?
    public var isDragging: Bool
    public var isSplitDividerDragging: Bool

    public init(
        generation: UInt64 = 0,
        location: CGPoint = .zero,
        timestamp: TimeInterval = 0,
        isDragging: Bool = false,
        isSplitDividerDragging: Bool = false
    ) {
        self.generation = generation
        self.location = location
        self.timestamp = timestamp
        self.isDragging = isDragging
        self.isSplitDividerDragging = isSplitDividerDragging
    }
}

/// Return value from `EventRouter.route(...)`: strictly decides whether EventHub passes, swallows, or rewrites `CGEvent`.
public enum TapDisposition: Sendable, Equatable {
    case pass
    case consume
    case rewriteLocation(CGPoint)
}

/// Tap-thread-owned mutable state (never touched by MainActor).
public struct TapState: Sendable {
    public var sessionGeneration: UInt64 = 0
    public var lastLocation: CGPoint?
    public var heldRing = RingKey.off
    public var ringCancelled = false
    public var modifierStart: TimeInterval?
    public var isLeftButtonDown: Bool = false
    public var ownsMissionControlClick: Bool = false
    public var isSplitDividerDragActive: Bool = false
    public var splitDividerStartLocation: CGPoint = .zero
    public var splitDividerMoved: Bool = false
    public var isDockClamping: Bool = false
    public var isPointerInDockZone: Bool = false
    public var lastDockHoverEmit: TimeInterval = 0
    fileprivate var dockClickPress: DockClickToggle.LeftPress?

    // Cmd-Tab Plus ownership
    public var isCmdTabActive: Bool = false
    public var modifierCancelled = false
    // Keep in sync with accepted search intents even when MainActor is busy.
    public var cmdTabQueryLength = 0
    public var cmdTabStartedAt: TimeInterval = 0
    public var cmdTabNavEpoch: UInt64 = 0
    public var ownedKeyDownCodes: UInt64 = 0 // bitset for keyCodes 0..63

    // TrackFlow scroll ownership
    public var isTrackFlowActive: Bool = false
    public var trackFlowIsPhaseLess: Bool = false
    public var lastTrackFlowScrollAt: TimeInterval = 0
    public var aeroShake = AeroShakeDetector()

    public init() {}

    public mutating func resetActiveSessions() {
        heldRing = .off
        ringCancelled = false
        isCmdTabActive = false
        ownedKeyDownCodes = 0
        isTrackFlowActive = false
        trackFlowIsPhaseLess = false
        modifierStart = nil
        isLeftButtonDown = false
        ownsMissionControlClick = false
        isSplitDividerDragActive = false
        isDockClamping = false
        dockClickPress = nil
        aeroShake.reset()
        sessionGeneration &+= 1
    }

    public mutating func markKeyOwned(_ keyCode: UInt16) {
        if keyCode < 64 { ownedKeyDownCodes |= (1 << UInt64(keyCode)) }
    }

    public mutating func consumeOwnedKey(_ keyCode: UInt16) -> Bool {
        guard keyCode < 64 else { return false }
        let mask: UInt64 = 1 << UInt64(keyCode)
        if (ownedKeyDownCodes & mask) != 0 {
            ownedKeyDownCodes &= ~mask
            return true
        }
        return false
    }
}

/// Concrete, zero-allocation output sink directly referencing the lock-free ring & motion triple buffer.
/// Eliminates all closure-context heap allocations in both Debug and Release builds.
public struct TapOutput {
    private let ring: SPSCRingBuffer<TapIntent>
    private let motionBox: TripleBuffer<CoalescedMotion>
    public var needsWake: Bool = false
    public var droppedCount: Int = 0

    public init(ring: SPSCRingBuffer<TapIntent>, motionBox: TripleBuffer<CoalescedMotion>) {
        self.ring = ring
        self.motionBox = motionBox
    }

    @inline(__always)
    public func hasCapacity(for count: Int) -> Bool {
        ring.availableSpace >= count
    }

    /// Emit a non-terminal intent (keeps at least `reserveTerminal` slots free so end/cancel/commit never drop).
    @discardableResult
    @inline(__always)
    public mutating func emit(_ intent: TapIntent, terminal: Bool = false) -> Bool {
        if !terminal && ring.availableSpace <= 4 {
            droppedCount += 1
            return false
        }
        if ring.push(intent) {
            needsWake = true
            return true
        } else {
            droppedCount += 1
            return false
        }
    }

    @inline(__always)
    public mutating func emitMotion(_ motion: CoalescedMotion) {
        motionBox.publish(motion)
        needsWake = true
    }
}

/// Pure, zero-allocation, deterministic tap-thread event router.
/// Enforces priority order: ShortcutRecorder passthrough > Cmd-Tab Plus > DockPreview scroll > TrackFlow > Mission Control Pro > Dock Lock/Preview > SplitDivider > Drag/AeroShake.
public enum EventRouter {
    // macOS virtual key codes
    public static let kVK_Return: UInt16 = 0x24
    public static let kVK_Tab: UInt16 = 0x30
    public static let kVK_Grave: UInt16 = 0x32
    public static let kVK_Escape: UInt16 = 0x35
    public static let kVK_Q: UInt16 = 0x0C
    public static let kVK_W: UInt16 = 0x0D
    public static let kVK_H: UInt16 = 0x04
    public static let kVK_LeftArrow: UInt16 = 0x7B
    public static let kVK_RightArrow: UInt16 = 0x7C
    public static let kVK_DownArrow: UInt16 = 0x7D
    public static let kVK_UpArrow: UInt16 = 0x7E
    public static let cmdTabWatchdogSeconds: TimeInterval = 20.0
    public static let phaseLessWheelIdleReleaseSeconds: TimeInterval = 0.28

    public static func route(
        sample: InputSample,
        policy: TapPolicy,
        state: inout TapState,
        output: inout TapOutput
    ) -> TapDisposition {
        if state.heldRing != .off {
            let owned = sample.keyCode == state.heldRing.rawValue
            if owned && sample.kind == .keyUp {
                let commit = !state.ringCancelled && policy.isReady && !policy.isRecordingShortcut && policy.ringKey == state.heldRing
                state.heldRing = .off
                output.emit(.ringEnd(commit ? sample.location : nil, state.sessionGeneration), terminal: true)
                return .consume
            }
            if owned && sample.kind == .keyDown && sample.isAutoRepeat { return .consume }
            if sample.kind == .leftMouseDown || sample.kind == .otherMouseDown || sample.kind == .keyDown ||
                sample.kind == .scrollWheel || !policy.isReady || policy.isRecordingShortcut {
                if !state.ringCancelled { output.emit(.ringEnd(nil, state.sessionGeneration), terminal: true) }
                state.ringCancelled = true
                if sample.kind == .keyDown && sample.keyCode == kVK_Escape {
                    state.markKeyOwned(sample.keyCode)
                    return .consume
                }
            }
        }
        if let start = state.modifierStart {
            if sample.kind == .keyDown && sample.keyCode == kVK_Escape {
                state.markKeyOwned(sample.keyCode)
                if !state.modifierCancelled {
                    output.emit(.modifierCancel(state.sessionGeneration), terminal: true)
                    state.modifierCancelled = true
                }
                return .consume
            }
            // Own the rest of the mouse sequence even after cancellation.
            if state.modifierCancelled && sample.kind == .leftMouseDragged { return .consume }
            if sample.kind == .leftMouseDragged {
                var motion = CoalescedMotion(generation: policy.generation, location: sample.location,
                                             timestamp: sample.timestamp)
                motion.modifierStart = start
                output.emitMotion(motion)
                return .consume
            }
            if sample.kind == .leftMouseUp {
                state.modifierStart = nil
                state.isLeftButtonDown = false
                if state.modifierCancelled { return .consume }
                output.emit(.modifierEnd(sample.location, state.sessionGeneration), terminal: true)
                return .consume
            }
        }
        if state.ownsMissionControlClick {
            if sample.kind == .leftMouseDragged { return .consume }
            if sample.kind == .leftMouseUp {
                state.lastLocation = sample.location
                state.isLeftButtonDown = false
                state.ownsMissionControlClick = false
                return .consume
            }
        }
        guard policy.isReady else {
            if state.isCmdTabActive {
                state.isCmdTabActive = false
                output.emit(.cmdTabCancel(generation: state.sessionGeneration), terminal: true)
            }
            if state.isTrackFlowActive {
                state.isTrackFlowActive = false
                state.trackFlowIsPhaseLess = false
                output.emit(.trackFlowCancel(generation: state.sessionGeneration), terminal: true)
            }
            if state.isSplitDividerDragActive {
                state.isSplitDividerDragActive = false
            }
            state.isDockClamping = false
            return .pass
        }

        // Clear Dock clamp state immediately if Dock Lock is disabled or suspended (e.g. fullscreen)
        if !policy.dockLockEnabled || policy.dockRevealGuards.isEmpty {
            state.isDockClamping = false
        }

        // Watchdog for Cmd-Tab (e.g. if Secure Input dropped a flagsChanged release)
        if state.isCmdTabActive && (!policy.commandTabPlusEnabled ||
            (sample.timestamp - state.cmdTabStartedAt) > cmdTabWatchdogSeconds) {
            state.isCmdTabActive = false
            state.ownedKeyDownCodes = 0
            output.emit(.cmdTabCancel(generation: state.sessionGeneration), terminal: true)
        }

        // Auto-release tap ownership for phase-less wheel TrackFlow sessions once idle timeout elapses
        if state.isTrackFlowActive && state.trackFlowIsPhaseLess
            && !(sample.kind == .keyDown && sample.keyCode == kVK_Escape)
            && (sample.timestamp - state.lastTrackFlowScrollAt) >= phaseLessWheelIdleReleaseSeconds {
            state.isTrackFlowActive = false
            state.trackFlowIsPhaseLess = false
            output.emit(.trackFlowEnd(timestamp: sample.timestamp, generation: state.sessionGeneration), terminal: true)
        }

        switch sample.kind {
        case .keyDown:
            if policy.ringKey != .off, sample.keyCode == policy.ringKey.rawValue, sample.modifiers.isEmpty,
               !sample.isAutoRepeat, !policy.isRecordingShortcut, !policy.missionControlActive,
               !state.isLeftButtonDown, !state.isTrackFlowActive, !state.isCmdTabActive,
               output.emit(.ringBegin(sample.location, state.sessionGeneration)) {
                state.ringCancelled = false
                state.heldRing = policy.ringKey
                return .consume
            }
            return handleKeyDown(sample: sample, policy: policy, state: &state, output: &output)

        case .keyUp:
            if state.consumeOwnedKey(sample.keyCode) {
                return .consume
            }
            return .pass

        case .flagsChanged:
            if let location = state.dockClickPress?.location {
                state.dockClickPress?.record(location: location, modifiers: sample.modifiers)
            }
            if state.isCmdTabActive && !sample.modifiers.contains(policy.switcherTrigger) {
                state.isCmdTabActive = false
                state.ownedKeyDownCodes = 0
                output.emit(.cmdTabCommit(generation: state.sessionGeneration), terminal: true)
            }
            return .pass

        case .scrollWheel:
            return handleScroll(sample: sample, policy: policy, state: &state, output: &output)

        case .mouseMoved:
            let prev = state.lastLocation
            state.lastLocation = sample.location

            // Dock Lock reveal-edge clamp
            if policy.dockLockEnabled,
               let clamped = DockLockPolicy.evaluate(
                   previous: prev,
                   proposed: sample.location,
                   guards: policy.dockRevealGuards,
                   isClamping: &state.isDockClamping
               ) {
                state.lastLocation = clamped
                return .rewriteLocation(clamped)
            }

            // Dock hover prefilter (O(displays) rect check; zero AX inside tap)
            if policy.dockPreviewEnabled {
                let inDock = policy.dockHoverBounds.contains { $0.contains(sample.location) }
                if inDock {
                    state.isPointerInDockZone = true
                    if sample.timestamp - state.lastDockHoverEmit >= 0.032 {
                        state.lastDockHoverEmit = sample.timestamp
                        output.emit(.dockHover(location: sample.location, timestamp: sample.timestamp, generation: policy.generation))
                    }
                } else if state.isPointerInDockZone {
                    state.isPointerInDockZone = false
                    output.emit(.dockHoverExit(generation: policy.generation), terminal: true)
                }
            }

            output.emitMotion(CoalescedMotion(
                generation: policy.generation,
                location: sample.location,
                timestamp: sample.timestamp,
                isDragging: false,
                isSplitDividerDragging: false
            ))
            return .pass

        case .leftMouseDown:
            state.modifierStart = nil
            if !policy.isRecordingShortcut, !policy.missionControlActive, !sample.modifiers.isEmpty,
               sample.modifiers == policy.moveChord || sample.modifiers == policy.resizeChord,
               output.emit(.modifierBegin(ModifierDrag(start: sample.location, resize: sample.modifiers == policy.resizeChord),
                                          sample.timestamp, state.sessionGeneration)) {
                state.modifierCancelled = false
                state.modifierStart = sample.timestamp
                state.isLeftButtonDown = true
                state.dockClickPress = nil
                return .consume
            }
            state.lastLocation = sample.location
            state.isLeftButtonDown = true
            state.dockClickPress = nil
            state.aeroShake.reset()

            if policy.missionControlProEnabled, policy.missionControlActive, policy.missionControlHasVerifiedTarget,
               MissionControlHitTesting.closeDiscContains(sample.location, in: policy.missionControlCloseButtonRect),
               output.emit(.missionControlCloseButton(
                   location: sample.location, targetToken: policy.missionControlCloseButtonToken
               ), terminal: true) {
                state.ownsMissionControlClick = true
                return .consume
            }

            // Exclusive Split Divider ownership when clicking directly on visible seam handle
            if !policy.splitDividerHotRect.isEmpty && policy.splitDividerHotRect.contains(sample.location) {
                state.isSplitDividerDragActive = true
                state.splitDividerStartLocation = sample.location
                state.splitDividerMoved = false
                output.emit(.splitDividerMouseDown(
                    location: sample.location,
                    timestamp: sample.timestamp,
                    generation: policy.generation
                ), terminal: true)
                return .consume
            }

            if policy.flickDockEnabled, sample.modifiers.isEmpty,
               DockClickToggle.contains(sample.location, in: policy.dockHoverBounds, excluding: policy.dockPreviewPanelRect) {
                state.dockClickPress = DockClickToggle.LeftPress(location: sample.location, timestamp: sample.timestamp)
            }
            output.emit(.mouseDown(
                location: sample.location,
                modifiers: sample.modifiers,
                timestamp: sample.timestamp,
                generation: state.sessionGeneration
            ), terminal: true)
            return .pass

        case .leftMouseDragged:
            state.lastLocation = sample.location
            state.dockClickPress?.record(location: sample.location, modifiers: sample.modifiers)
            if state.isSplitDividerDragActive {
                if !state.splitDividerMoved && hypot(
                    sample.location.x - state.splitDividerStartLocation.x,
                    sample.location.y - state.splitDividerStartLocation.y
                ) > 2 {
                    state.splitDividerMoved = true
                }
                output.emitMotion(CoalescedMotion(
                    generation: policy.generation,
                    location: sample.location,
                    timestamp: sample.timestamp,
                    isDragging: false,
                    isSplitDividerDragging: true
                ))
                return .consume
            }

            if policy.aeroShakeEnabled && state.aeroShake.record(x: sample.location.x, timestamp: sample.timestamp) {
                output.emit(.aeroShakeTriggered(timestamp: sample.timestamp, generation: policy.generation))
            }
            output.emitMotion(CoalescedMotion(
                generation: policy.generation,
                location: sample.location,
                timestamp: sample.timestamp,
                isDragging: true,
                isSplitDividerDragging: false
            ))
            return .pass

        case .leftMouseUp:
            state.lastLocation = sample.location
            state.isLeftButtonDown = false
            state.dockClickPress?.record(location: sample.location, modifiers: sample.modifiers)
            let dockPress = state.dockClickPress
            state.dockClickPress = nil
            state.aeroShake.reset()

            if state.isSplitDividerDragActive {
                state.isSplitDividerDragActive = false
                let didMove = state.splitDividerMoved || hypot(
                    sample.location.x - state.splitDividerStartLocation.x,
                    sample.location.y - state.splitDividerStartLocation.y
                ) > 2
                state.splitDividerMoved = false
                output.emit(.splitDividerMouseUp(
                    location: sample.location,
                    didMove: didMove,
                    timestamp: sample.timestamp,
                    generation: policy.generation
                ), terminal: true)
                return .consume
            }

            output.emit(.mouseUp(
                location: sample.location, timestamp: sample.timestamp, generation: state.sessionGeneration, dockPress: dockPress
            ), terminal: true)
            return .pass

        case .otherMouseDown:
            if sample.buttonNumber == 2 && policy.missionControlProEnabled && policy.missionControlActive && policy.missionControlHasVerifiedTarget {
                output.emit(.middleClick(location: sample.location, timestamp: sample.timestamp, generation: policy.generation), terminal: true)
                return .consume
            }
            return .pass
        }
    }

    private static func handleKeyDown(
        sample: InputSample,
        policy: TapPolicy,
        state: inout TapState,
        output: inout TapOutput
    ) -> TapDisposition {
        if sample.keyCode == kVK_Escape, state.isTrackFlowActive || policy.trackFlowSessionActive {
            state.isTrackFlowActive = false
            state.trackFlowIsPhaseLess = false
            state.markKeyOwned(sample.keyCode)
            output.emit(.trackFlowCancel(generation: state.sessionGeneration), terminal: true)
            return .consume
        }

        // Never intercept chords while the user is actively recording a shortcut in Settings
        if policy.isRecordingShortcut {
            return .pass
        }

        // 1. Cmd-Tab Plus trigger or active navigation
        if policy.commandTabPlusEnabled {
            let cmdOnly = sample.modifiers.subtracting(.shift) == policy.switcherTrigger

            if !state.isCmdTabActive {
                if cmdOnly && (sample.keyCode == kVK_Tab || sample.keyCode == kVK_Grave) {
                    guard output.hasCapacity(for: 8) else { return .pass }
                    state.sessionGeneration &+= 1
                    state.cmdTabQueryLength = 0
                    state.isCmdTabActive = true
                    state.cmdTabStartedAt = sample.timestamp
                    state.cmdTabNavEpoch &+= 1
                    state.markKeyOwned(sample.keyCode)
                    output.emit(.cmdTabOpen(
                        reverse: sample.modifiers.contains(.shift),
                        sameApp: sample.keyCode == kVK_Grave,
                        navEpoch: state.cmdTabNavEpoch,
                        generation: state.sessionGeneration
                    ), terminal: true)
                    return .consume
                }
            } else {
                state.cmdTabStartedAt = sample.timestamp
                if sample.keyCode == kVK_Escape {
                    state.isCmdTabActive = false
                    state.markKeyOwned(sample.keyCode)
                    output.emit(.cmdTabCancel(generation: state.sessionGeneration), terminal: true)
                    return .consume
                }
                if sample.keyCode == kVK_Return {
                    state.isCmdTabActive = false
                    state.markKeyOwned(sample.keyCode)
                    output.emit(.cmdTabCommit(generation: state.sessionGeneration), terminal: true)
                    return .consume
                }
                if sample.keyCode == kVK_Tab || sample.keyCode == kVK_Grave {
                    state.markKeyOwned(sample.keyCode)
                    if sample.keyCode == kVK_Tab {
                        state.cmdTabNavEpoch &+= 1
                    }
                    output.emit(.cmdTabStep(
                        reverse: sample.modifiers.contains(.shift),
                        sameApp: sample.keyCode == kVK_Grave,
                        navEpoch: state.cmdTabNavEpoch,
                        generation: state.sessionGeneration
                    ))
                    return .consume
                }
                if let dir = arrowDirection(for: sample.keyCode) {
                    state.markKeyOwned(sample.keyCode)
                    if dir == .left || dir == .right {
                        state.cmdTabNavEpoch &+= 1
                    }
                    output.emit(.cmdTabArrow(dir, navEpoch: state.cmdTabNavEpoch, generation: state.sessionGeneration))
                    return .consume
                }
                if state.cmdTabQueryLength == 0, let num = numberKey(for: sample.keyCode) {
                    state.markKeyOwned(sample.keyCode)
                    // Require EXACT dedicated navigation epoch match (immune to unrelated policy updates!)
                    // AND `num` within the rendered window count.
                    if policy.cmdTabWindowCountEpoch == state.cmdTabNavEpoch && num <= policy.cmdTabWindowCount {
                        state.isCmdTabActive = false
                        output.emit(.cmdTabNumber(num, generation: state.sessionGeneration), terminal: true)
                    }
                    return .consume
                }
                // Control reserves W/Q/H for actions. Bare letters always search.
                if !sample.modifiers.contains(.control), sample.keyCode <= 0x33 {
                    state.markKeyOwned(sample.keyCode)
                    if let length = Switcher.editedLength(state.cmdTabQueryLength, key: sample.keyCode),
                       output.emit(.cmdTabSearch(sample.keyCode, state.sessionGeneration)) {
                        state.cmdTabQueryLength = length
                    }
                    return .consume
                }
                if !sample.isAutoRepeat {
                    if sample.keyCode == kVK_W {
                        state.markKeyOwned(sample.keyCode)
                        output.emit(.cmdTabAction(.closeWindow, generation: state.sessionGeneration))
                        return .consume
                    }
                    if sample.keyCode == kVK_Q {
                        state.markKeyOwned(sample.keyCode)
                        output.emit(.cmdTabAction(.quitApp, generation: state.sessionGeneration))
                        return .consume
                    }
                    if sample.keyCode == kVK_H {
                        state.markKeyOwned(sample.keyCode)
                        output.emit(.cmdTabAction(.hideApp, generation: state.sessionGeneration))
                        return .consume
                    }
                }
            }
        }

        // 2. Verified 1-second Maximize Esc-undo (lower + upper time bounds)
        if sample.keyCode == kVK_Escape {
            if policy.maximizeUndoID != 0
                && sample.modifiers.isEmpty
                && sample.timestamp >= policy.maximizeUndoCommittedAt
                && sample.timestamp <= policy.maximizeUndoDeadline {
                state.markKeyOwned(sample.keyCode)
                output.emit(.maximizeUndoRequested(
                    undoID: policy.maximizeUndoID,
                    timestamp: sample.timestamp,
                    generation: policy.generation
                ), terminal: true)
                return .consume
            }
        }

        // 3. Mission Control Pro keyboard shortcuts (gated on verified hovered target!)
        if policy.missionControlProEnabled && policy.missionControlActive && policy.missionControlHasVerifiedTarget && sample.modifiers.contains(.command) {
            if sample.keyCode == kVK_W && !sample.isAutoRepeat {
                state.markKeyOwned(sample.keyCode)
                output.emit(.missionControlCloseShortcut(location: state.lastLocation ?? sample.location, quitApp: false, generation: policy.generation), terminal: true)
                return .consume
            }
            if sample.keyCode == kVK_Q && !sample.isAutoRepeat {
                state.markKeyOwned(sample.keyCode)
                output.emit(.missionControlCloseShortcut(location: state.lastLocation ?? sample.location, quitApp: true, generation: policy.generation), terminal: true)
                return .consume
            }
        }

        return .pass
    }

    private static func handleScroll(
        sample: InputSample,
        policy: TapPolicy,
        state: inout TapState,
        output: inout TapOutput
    ) -> TapDisposition {
        // 1. Dock preview panel scroll takes precedence over TrackFlow!
        if policy.dockPreviewEnabled {
            let overPreviewPanel = !policy.dockPreviewPanelRect.isEmpty && policy.dockPreviewPanelRect.contains(sample.location)
            if overPreviewPanel { return .pass }
            if state.isPointerInDockZone && sample.momentumPhase == .none {
                output.emit(.dockPreviewScroll(deltaY: sample.deltaY, location: sample.location, generation: policy.generation))
                return .pass
            }
        }

        guard policy.trackFlowEnabled else { return .pass }

        // Ignore post-lift inertia/momentum samples for TrackFlow selection!
        if sample.momentumPhase != .none {
            return state.isTrackFlowActive ? .consume : .pass
        }

        if !state.isTrackFlowActive {
            guard !policy.trackFlowRequiresOption || sample.modifiers.contains(.option) else { return .pass }
            let freshStart = sample.scrollPhase == .began || (sample.scrollPhase == .none && !sample.isContinuousScroll)
            let hitTitlebar = !policy.trackFlowTitlebarRect.isEmpty && policy.trackFlowTitlebarRect.contains(sample.location)
            if freshStart && hitTitlebar && output.hasCapacity(for: 8) {
                state.sessionGeneration &+= 1
                state.isTrackFlowActive = true
                state.trackFlowIsPhaseLess = (sample.scrollPhase == .none)
                state.lastTrackFlowScrollAt = sample.timestamp
                output.emit(.trackFlowBegin(
                    location: sample.location,
                    phaseLessWheel: state.trackFlowIsPhaseLess,
                    timestamp: sample.timestamp,
                    generation: state.sessionGeneration
                ), terminal: true)
                if sample.deltaX != 0 || sample.deltaY != 0 {
                    output.emit(.trackFlowScroll(
                        dx: sample.deltaX,
                        dy: sample.deltaY,
                        timestamp: sample.timestamp,
                        generation: state.sessionGeneration
                    ))
                }
                return .consume
            }
            return .pass
        } else {
            state.lastTrackFlowScrollAt = sample.timestamp
            switch sample.scrollPhase {
            case .ended:
                state.isTrackFlowActive = false
                state.trackFlowIsPhaseLess = false
                output.emit(.trackFlowEnd(timestamp: sample.timestamp, generation: state.sessionGeneration), terminal: true)
                return .consume
            case .cancelled:
                state.isTrackFlowActive = false
                state.trackFlowIsPhaseLess = false
                output.emit(.trackFlowCancel(generation: state.sessionGeneration), terminal: true)
                return .consume
            default:
                output.emit(.trackFlowScroll(
                    dx: sample.deltaX,
                    dy: sample.deltaY,
                    timestamp: sample.timestamp,
                    generation: state.sessionGeneration
                ))
                return .consume
            }
        }
    }

    private static func arrowDirection(for keyCode: UInt16) -> CardinalDirection? {
        switch keyCode {
        case kVK_LeftArrow:  return .left
        case kVK_RightArrow: return .right
        case kVK_UpArrow:    return .up
        case kVK_DownArrow:  return .down
        default:             return nil
        }
    }

    private static func numberKey(for keyCode: UInt16) -> Int? {
        switch keyCode {
        case 0x12: return 1
        case 0x13: return 2
        case 0x14: return 3
        case 0x15: return 4
        case 0x17: return 5
        case 0x16: return 6
        case 0x1A: return 7
        case 0x1C: return 8
        case 0x19: return 9
        default:   return nil
        }
    }
}

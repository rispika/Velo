import Cocoa
import CoreGraphics
import VeloAtomics
import VeloCore

/// Unified, zero-stall CGEventTap multiplexer running on a dedicated `QOS_CLASS_USER_INTERACTIVE` CFRunLoop thread.
/// Uses wait-free C11 acquire/release & atomic-exchange buffers (`TripleBuffer` + `SPSCRingBuffer`) with:
/// - Zero closure allocations on the tap callback (concrete `TapOutput`)
/// - Coalesced wake signaling (`wakePending` atomic flag)
/// - Out-of-band atomic `resetGeneration` (never drops tap-disabled recovery even if ring is full)
/// - Per-run lifecycle context with startup/shutdown synchronization (zero double-producer race)
/// - Bounded main-actor drain (max 64 intents per wake pass)
public final class EventHub: @unchecked Sendable {
    public static let shared = EventHub()

    public typealias IntentHandler = @MainActor (TapIntent) -> Void
    public typealias MotionHandler = @MainActor (CoalescedMotion) -> Void

    private final class RunContext: @unchecked Sendable {
        let readySem = DispatchSemaphore(value: 0)
        let exitSem = DispatchSemaphore(value: 0)
        var runLoop: CFRunLoop?
        var port: CFMachPort?
        var started = false
        var stopRequested = false
        let stateLock = NSLock()
    }

    private let policyBox = TripleBuffer<TapPolicy>(initial: TapPolicy())
    private let motionBox = TripleBuffer<CoalescedMotion>(initial: CoalescedMotion())
    private let intentRing = SPSCRingBuffer<TapIntent>(capacity: 512)

    private let wakePending: UnsafeMutablePointer<VeloAtomicU64>
    // AppKit may deliver magnify-ended before the main run loop drains the Escape intent.
    private let escapeEpoch: UnsafeMutablePointer<VeloAtomicU64>
    var trackFlowEscapeEpoch: UInt64 { velo_atomic_u64_load_acquire(escapeEpoch) }
    private let oobResetGen: UnsafeMutablePointer<VeloAtomicU64>
    private var lastObservedResetGen: UInt64 = 0

    private var activeRun: RunContext?
    private var mainWakeSource: CFRunLoopSource?
    private var tapState = TapState()
    private var lastMotionGeneration: UInt64 = 0
    private var lastMotionTimestamp: TimeInterval = 0

    @MainActor private var intentHandlers: [UUID: IntentHandler] = [:]
    @MainActor private var motionHandlers: [UUID: MotionHandler] = [:]

    private init() {
        escapeEpoch = .allocate(capacity: 1)
        velo_atomic_u64_init(escapeEpoch, 0)
        wakePending = .allocate(capacity: 1)
        oobResetGen = .allocate(capacity: 1)
        velo_atomic_u64_init(wakePending, 0)
        velo_atomic_u64_init(oobResetGen, 0)
    }

    deinit {
        escapeEpoch.deallocate()
        wakePending.deallocate()
        oobResetGen.deallocate()
    }

    @MainActor
    public var isRunning: Bool { activeRun != nil }

    /// Publish an updated `TapPolicy` snapshot from MainActor to the tap thread (wait-free).
    @MainActor
    public func publishPolicy(_ policy: TapPolicy) {
        policyBox.publish(policy)
    }

    @MainActor
    @discardableResult
    public func addIntentHandler(_ handler: @escaping IntentHandler) -> UUID {
        let id = UUID()
        intentHandlers[id] = handler
        return id
    }

    @MainActor
    @discardableResult
    public func addMotionHandler(_ handler: @escaping MotionHandler) -> UUID {
        let id = UUID()
        motionHandlers[id] = handler
        return id
    }

    @MainActor
    public func removeHandler(_ id: UUID) {
        intentHandlers.removeValue(forKey: id)
        motionHandlers.removeValue(forKey: id)
    }

    /// Start the dedicated-thread CGEventTap. Safe to call repeatedly; guarantees single live producer.
    @MainActor
    public func start() {
        guard activeRun == nil else { return }
        guard AXIsProcessTrusted() else { return }

        installMainWakeSource()
        let ctx = RunContext()
        activeRun = ctx

        let thread = Thread { [weak self] in
            self?.runTapLoop(context: ctx)
        }
        thread.name = "com.velo.eventhub.tap"
        thread.qualityOfService = .userInteractive
        thread.start()

        // Wait for tap startup ack; if startup fails or times out, cancel the run and wait for exit
        // before clearing `activeRun` so a second producer can NEVER enter the shared SPSC buffers.
        let ready = ctx.readySem.wait(timeout: .now() + .milliseconds(400))
        ctx.stateLock.lock()
        let started = (ready == .success) && ctx.started
        if !started {
            ctx.stopRequested = true
            let port = ctx.port
            let rl = ctx.runLoop
            ctx.stateLock.unlock()
            if let port { CGEvent.tapEnable(tap: port, enable: false) }
            if let rl { CFRunLoopStop(rl) }
            if ctx.exitSem.wait(timeout: .now() + .milliseconds(500)) == .success {
                activeRun = nil
            }
        } else {
            ctx.stateLock.unlock()
        }
    }

    /// Synchronously stops the tap thread and only clears `activeRun` after confirmed thread exit.
    /// If exit times out, the exiting tap thread clears `activeRun` asynchronously on MainActor when it finishes.
    @MainActor
    public func stop() {
        guard let ctx = activeRun else { return }

        ctx.stateLock.lock()
        ctx.stopRequested = true
        let port = ctx.port
        let rl = ctx.runLoop
        ctx.stateLock.unlock()

        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let rl { CFRunLoopStop(rl) }

        let exited = ctx.exitSem.wait(timeout: .now() + .seconds(1)) == .success
        guard exited else { return }
        finishStop(context: ctx)
    }

    @MainActor
    private func finishStop(context: RunContext) {
        guard activeRun === context else { return }
        activeRun = nil
        if let wake = mainWakeSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), wake, .commonModes)
            CFRunLoopSourceInvalidate(wake)
            mainWakeSource = nil
        }
        velo_atomic_u64_store_release(wakePending, 0)
    }

    // MARK: - Main RunLoop Wake Source

    @MainActor
    private func installMainWakeSource() {
        guard mainWakeSource == nil else { return }
        var ctx = CFRunLoopSourceContext()
        ctx.version = 0
        ctx.info = Unmanaged.passUnretained(self).toOpaque()
        ctx.perform = { info in
            guard let info else { return }
            let hub = Unmanaged<EventHub>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated {
                hub.drainOnMainActor()
            }
        }
        if let src = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx) {
            mainWakeSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        }
    }

    @MainActor
    private func drainOnMainActor() {
        velo_atomic_u64_store_release(wakePending, 0)

        // When a tap-disabled reset occurred, deliver `.tapDisabledReset` FIRST, then only skip
        // stale pre-reset session intents (`generation < resetGen`), preserving any fresh post-reset
        // intents (e.g., a fresh Cmd-Tab open with `generation >= resetGen`)!
        let resetGen = velo_atomic_u64_load_acquire(oobResetGen)
        let didReset = resetGen != lastObservedResetGen
        if didReset {
            lastObservedResetGen = resetGen
            for handler in intentHandlers.values {
                handler(.tapDisabledReset(generation: resetGen))
            }
        }

        // Bounded drain: intents run in chronological order BEFORE coalesced motion.
        // Always filter stale pre-reset session intents across ALL subsequent drain batches!
        let minSessionGen = lastObservedResetGen
        let hasMore = intentRing.drain(limit: 64) { intent in
            if minSessionGen > 0 && Self.isStalePreResetIntent(intent, resetGen: minSessionGen) {
                return
            }
            for handler in intentHandlers.values {
                handler(intent)
            }
        }

        let motion = motionBox.readLatest()
        if motion.timestamp > lastMotionTimestamp || motion.generation != lastMotionGeneration {
            lastMotionTimestamp = motion.timestamp
            lastMotionGeneration = motion.generation
            for handler in motionHandlers.values {
                handler(motion)
            }
        }

        if hasMore {
            wakeMainRunLoop()
        }
    }

    private static func isStalePreResetIntent(_ intent: TapIntent, resetGen: UInt64) -> Bool {
        switch intent {
        case .ringBegin(_, let g), .ringEnd(_, let g),
             .mouseDown(_, _, _, let g),
             .mouseUp(_, _, let g, _),
             .modifierBegin(_, _, let g),
             .modifierEnd(_, let g), .modifierCancel(let g),
             .cmdTabSearch(_, let g),
             .cmdTabOpen(_, _, _, let g),
             .cmdTabStep(_, _, _, let g),
             .cmdTabArrow(_, _, let g),
             .cmdTabNumber(_, let g),
             .cmdTabAction(_, let g),
             .cmdTabCommit(let g),
             .cmdTabCancel(let g),
             .trackFlowBegin(_, _, _, let g),
             .trackFlowScroll(_, _, _, let g),
             .trackFlowEnd(_, let g),
             .trackFlowCancel(let g):
            return g < resetGen
        default:
            return false
        }
    }

    @inline(__always)
    private func wakeMainRunLoop() {
        // Coalesce wake signals: only call CFRunLoopSourceSignal when transitioning 0 -> 1.
        if velo_atomic_u64_exchange_acq_rel(wakePending, 1) == 0 {
            if let wake = mainWakeSource {
                CFRunLoopSourceSignal(wake)
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }

    // MARK: - Dedicated Tap Thread

    private func runTapLoop(context: RunContext) {
        defer {
            context.exitSem.signal()
            Task { @MainActor [weak self] in
                self?.finishStop(context: context)
            }
        }

        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .otherMouseDown, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
        ]
        var mask: CGEventMask = 0
        for t in types { mask |= (1 << t.rawValue) }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let hub = Unmanaged<EventHub>.fromOpaque(refcon).takeUnretainedValue()
                return hub.handleTapEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: refcon
        ),
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            context.readySem.signal()
            return
        }

        let rl = CFRunLoopGetCurrent()
        context.stateLock.lock()
        let alreadyStopped = context.stopRequested
        if !alreadyStopped {
            context.port = port
            context.runLoop = rl
            context.started = true
        }
        context.stateLock.unlock()
        context.readySem.signal()

        if alreadyStopped {
            CFMachPortInvalidate(port)
            return
        }

        tapState.resetActiveSessions()
        CFRunLoopAddSource(rl, src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        CFRunLoopRun()

        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopRemoveSource(rl, src, .commonModes)
        CFMachPortInvalidate(port)

        context.stateLock.lock()
        context.port = nil
        context.runLoop = nil
        context.stateLock.unlock()
    }

    /// Hot-path tap callback: zero closure allocations, zero locks, zero IPC.
    private func handleTapEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        let startNS = DispatchTime.now().uptimeNanoseconds

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Telemetry.shared.recordTapDisabled()
            tapState.resetActiveSessions()
            // Out-of-band atomic reset generation cannot be lost even when ring is full.
            velo_atomic_u64_store_release(oobResetGen, tapState.sessionGeneration)
            wakeMainRunLoop()
            if let ctx = activeRun {
                ctx.stateLock.lock()
                let port = ctx.port
                ctx.stateLock.unlock()
                if let port { CGEvent.tapEnable(tap: port, enable: true) }
            }
            return Unmanaged.passUnretained(event)
        }

        guard let sample = Self.decodeSample(type: type, event: event) else {
            return Unmanaged.passUnretained(event)
        }

        let policy = policyBox.readLatest()
        var output = TapOutput(ring: intentRing, motionBox: motionBox)

        if sample.kind == .keyDown, sample.keyCode == EventRouter.kVK_Escape, policy.trackFlowSessionActive {
            velo_atomic_u64_store_release(escapeEpoch, trackFlowEscapeEpoch &+ 1)
        }
        let disposition = EventRouter.route(
            sample: sample,
            policy: policy,
            state: &tapState,
            output: &output
        )

        if output.droppedCount > 0 {
            for _ in 0..<output.droppedCount {
                Telemetry.shared.recordDroppedIntent()
            }
        }
        if output.needsWake {
            wakeMainRunLoop()
        }

        let elapsedUS = (DispatchTime.now().uptimeNanoseconds &- startNS) / 1000
        Telemetry.shared.recordTapCallback(microseconds: elapsedUS)

        switch disposition {
        case .pass:
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        case .rewriteLocation(let newPoint):
            event.location = newPoint
            return Unmanaged.passUnretained(event)
        }
    }

    @inline(__always)
    private static func decodeSample(type: CGEventType, event: CGEvent) -> InputSample? {
        let kind: InputEventKind
        switch type {
        case .mouseMoved:       kind = .mouseMoved
        case .leftMouseDown:    kind = .leftMouseDown
        case .leftMouseDragged: kind = .leftMouseDragged
        case .leftMouseUp:      kind = .leftMouseUp
        case .otherMouseDown:   kind = .otherMouseDown
        case .scrollWheel:      kind = .scrollWheel
        case .keyDown:          kind = .keyDown
        case .keyUp:            kind = .keyUp
        case .flagsChanged:     kind = .flagsChanged
        default:                return nil
        }

        let flags = event.flags
        var mods: InputModifiers = []
        if flags.contains(.maskCommand)   { mods.insert(.command) }
        if flags.contains(.maskShift)     { mods.insert(.shift) }
        if flags.contains(.maskAlternate) { mods.insert(.option) }
        if flags.contains(.maskControl)   { mods.insert(.control) }

        let now = ProcessInfo.processInfo.systemUptime
        let location = event.location
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var keyCode: UInt16 = 0
        var btn: Int32 = 0
        var autoRepeat = false
        var scrollPhase: ScrollPhase = .none
        var momentumPhase: ScrollPhase = .none
        var isContinuous = false

        switch kind {
        case .keyDown, .keyUp:
            keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            autoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        case .otherMouseDown:
            btn = Int32(truncatingIfNeeded: event.getIntegerValueField(.mouseEventButtonNumber))
        case .scrollWheel:
            isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            if isContinuous {
                dx = CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2))
                dy = CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1))
            } else {
                dx = CGFloat(event.getIntegerValueField(.scrollWheelEventDeltaAxis2)) * 18
                dy = CGFloat(event.getIntegerValueField(.scrollWheelEventDeltaAxis1)) * 18
            }
            scrollPhase = decodeScrollPhase(event.getIntegerValueField(.scrollWheelEventScrollPhase))
            momentumPhase = decodeMomentumPhase(event.getIntegerValueField(.scrollWheelEventMomentumPhase))
        default:
            break
        }

        return InputSample(
            timestamp: now,
            kind: kind,
            location: location,
            deltaX: dx,
            deltaY: dy,
            keyCode: keyCode,
            buttonNumber: btn,
            modifiers: mods,
            isAutoRepeat: autoRepeat,
            scrollPhase: scrollPhase,
            momentumPhase: momentumPhase,
            isContinuousScroll: isContinuous
        )
    }

    @inline(__always)
    private static func decodeScrollPhase(_ raw: Int64) -> ScrollPhase {
        switch raw {
        case 1:   return .began
        case 2:   return .changed
        case 4:   return .ended
        case 8:   return .cancelled
        case 128: return .mayBegin
        default:  return .none
        }
    }

    /// Momentum phase uses distinct values (`kCGMomentumScrollPhaseBegin = 1`, `Continue = 2`, `End = 3`).
    @inline(__always)
    private static func decodeMomentumPhase(_ raw: Int64) -> ScrollPhase {
        switch raw {
        case 1:  return .began
        case 2:  return .changed
        case 3:  return .ended
        default: return .none
        }
    }
}

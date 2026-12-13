import ApplicationServices
import Cocoa
import Darwin
import VeloCore

/// Outcome of checking whether a previously identified window still exists.
public enum WindowExistence: Sendable, Equatable {
    case exists
    case missing
    case timedOut
}

/// Bounded, off-tap Accessibility executor with:
/// - Per-app striped serial queues (a hung Dock or Electron app never stalls unrelated app commands)
/// - Strict 150ms per-call messaging timeout on BOTH app/window AND queried sub-elements (e.g., close button)
/// - Exact window identity resolution (ZERO dangerous fallback to `elements.first`!)
/// - Optional dlsym resolution of `_AXUIElementGetWindow`
/// - Batched attribute reads (`AXUIElementCopyMultipleAttributeValues`)
/// - Verified Chromium/Electron `AXEnhancedUserInterface` bypass & restoration
/// - Quantized `size -> position -> size` frame writes + post-write verification
public final class AXExecutor: @unchecked Sendable {
    public static let shared = AXExecutor()

    private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let axGetWindowFn: AXGetWindowFn? = {
        guard let sym = dlsym(dlopen(nil, RTLD_LAZY), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: AXGetWindowFn.self)
    }()

    /// 8-stripe serial queue pool keyed by PID so operations per app are strictly serialized
    /// while unrelated apps execute in parallel.
    private let stripes: [DispatchQueue] = (0..<8).map {
        DispatchQueue(label: "com.velo.ax.stripe.\($0)", qos: .userInteractive)
    }
    private let generalQueue = DispatchQueue(label: "com.velo.ax.general", qos: .userInteractive)
    private let timeoutSeconds: Float = 0.15

    /// Validated fallback AX handle cache for windows that lack a CGWindowID (e.g., some minimized windows).
    private let handleLock = NSLock()
    private var axElementCache: [WindowID: AXUIElement] = [:]

    private init() {}

    /// Execute general off-main AX work.
    public func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { cont in
            generalQueue.async { cont.resume(returning: work()) }
        }
    }

    /// Execute per-app serialized off-main AX work.
    public func runForApp<T: Sendable>(pid: pid_t, _ work: @escaping @Sendable () -> T) async -> T {
        let q = stripes[Int(abs(pid)) % stripes.count]
        return await withCheckedContinuation { cont in
            q.async { cont.resume(returning: work()) }
        }
    }

    public func cgWindowID(for element: AXUIElement) -> CGWindowID? {
        guard let fn = Self.axGetWindowFn else { return nil }
        var wid: CGWindowID = 0
        let err = fn(element, &wid)
        return (err == .success && wid != 0) ? wid : nil
    }

    /// Resolve the focused window of the frontmost app as a pure `WindowDescriptor` (Quartz coords).
    public func focusedWindow(displays: DisplaySnapshot) -> WindowDescriptor? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appEl = makeAppElement(pid: app.processIdentifier)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
              let winRef = focusedRef,
              CFGetTypeID(winRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let win = winRef as! AXUIElement
        return describe(window: win, owner: WindowIndex.shared.appInstance(for: app), displays: displays, isFocused: true)
    }

    /// Enumerate all AX windows of an app (includes minimized windows, which CGWindowList omits).
    public func windows(
        for app: NSRunningApplication,
        displays: DisplaySnapshot,
        standardOnly: Bool = false,
        visibleCGWindowIDs: Set<CGWindowID>? = nil
    ) -> [WindowDescriptor] {
        let appEl = makeAppElement(pid: app.processIdentifier)
        var listRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &listRef) == .success,
              let elements = listRef as? [AXUIElement] else {
            return []
        }
        let owner = WindowIndex.shared.appInstance(for: app)
        return elements.compactMap {
            describe(window: $0, owner: owner, displays: displays, isFocused: false,
                     standardOnly: standardOnly, visibleCGWindowIDs: visibleCGWindowIDs)
        }
    }

    /// Strictly resolve `WindowID` to its exact `AXUIElement`.
    /// NEVER falls back to `elements.first` — prevents closing/mutating the wrong sibling window!
    public func resolveElement(for id: WindowID) -> (element: AXUIElement?, timedOut: Bool) {
        let pid = id.pid
        guard pid > 0 else { return (nil, false) }
        let targetCGID = id.cgWindowID
        let appEl = makeAppElement(pid: pid)
        var listRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &listRef)
        if err == .cannotComplete {
            return (nil, true)
        }
        guard err == .success, let elements = listRef as? [AXUIElement] else {
            return (nil, false)
        }

        // 1. Exact CGWindowID match
        if targetCGID != 0 {
            for el in elements where cgWindowID(for: el) == targetCGID {
                AXUIElementSetMessagingTimeout(el, timeoutSeconds)
                return (el, false)
            }
        }

        // 2. Exact CFEqual match against validated cached AX handle (for windows without CGWindowID)
        handleLock.lock()
        let cached = axElementCache[id]
        handleLock.unlock()
        if let cached {
            for el in elements where CFEqual(el, cached) {
                AXUIElementSetMessagingTimeout(el, timeoutSeconds)
                return (el, false)
            }
            // Stale cached handle — prune it
            handleLock.lock()
            axElementCache.removeValue(forKey: id)
            handleLock.unlock()
        }

        return (nil, false)
    }

    /// Batched single-IPC read of position, size, minimized, fullscreen, title, subrole.
    public func describe(
        window: AXUIElement,
        owner: AppInstanceID,
        displays: DisplaySnapshot,
        isFocused: Bool,
        standardOnly: Bool = false,
        visibleCGWindowIDs: Set<CGWindowID>? = nil
    ) -> WindowDescriptor? {
        AXUIElementSetMessagingTimeout(window, timeoutSeconds)
        let attrs: [CFString] = [
            kAXPositionAttribute as CFString,
            kAXSizeAttribute as CFString,
            kAXMinimizedAttribute as CFString,
            kAXTitleAttribute as CFString,
            kAXSubroleAttribute as CFString,
            "AXFullScreen" as CFString,
            kAXRoleAttribute as CFString,
        ]
        var valuesRef: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, attrs as CFArray, [], &valuesRef) == .success,
              let values = valuesRef as? [AnyObject],
              values.count == attrs.count else {
            return nil
        }

        // Reject non-window AX elements (e.g., Finder's desktop `AXScrollArea` entry in `AXWindows`).
        if let role = values[6] as? String, !role.isEmpty, role != (kAXWindowRole as String) {
            return nil
        }

        let subrole = values[4] as? String
        if standardOnly && subrole != (kAXStandardWindowSubrole as String) {
            return nil
        }
        let isFinder = owner.bundleID == "com.apple.finder"
        if isFinder {
            // Finder exposes its invisible Desktop container in `AXWindows` with empty/non-standard subrole.
            guard subrole == (kAXStandardWindowSubrole as String)
                || subrole == (kAXDialogSubrole as String) else {
                return nil
            }
        } else if let subrole, subrole != (kAXStandardWindowSubrole as String)
            && subrole != (kAXDialogSubrole as String) && !subrole.isEmpty {
            return nil
        }

        var origin = CGPoint.zero
        var size = CGSize.zero
        let hasPos = CFGetTypeID(values[0]) == AXValueGetTypeID()
            && AXValueGetValue(values[0] as! AXValue, .cgPoint, &origin)
        let hasSize = CFGetTypeID(values[1]) == AXValueGetTypeID()
            && AXValueGetValue(values[1] as! AXValue, .cgSize, &size)
        guard hasPos && hasSize && size.width >= 60 && size.height >= 40 else { return nil }

        let frame = CGRect(origin: origin, size: size)
        let minimized = (values[2] as? Bool) ?? false
        let title = values[3] as? String
        let fullscreen = (values[5] as? Bool) ?? false

        let cgID = cgWindowID(for: window)
        if isFinder {
            if let cgID {
                // Exclude Finder's desktop icon layer (`kCGDesktopIconWindowLevel`) and non-normal helper layers.
                if let layer = WindowIndex.shared.layerForCGWindow(cgID), layer != 0 {
                    return nil
                }
            } else if !minimized && (title?.isEmpty ?? true) {
                return nil
            }
        }
        let wid: WindowID
        if let cgID {
            wid = WindowID(cgWindowID: cgID, pid: owner.pid)
        } else {
            // Synthesize unique non-CG ID (high bit 0x8000_0000 marks synthetic) and cache validated handle
            let synth = UInt32(truncatingIfNeeded: CFHash(window)) | 0x8000_0000
            wid = WindowID(cgWindowID: synth, pid: owner.pid)
            cacheHandle(window, for: wid)
        }

        return WindowDescriptor(
            id: wid,
            owner: owner,
            cgID: cgID,
            frame: frame,
            title: title,
            displayID: displays.display(for: frame)?.id,
            capabilities: .standard,
            state: WindowState(
                isMinimized: minimized,
                isFullscreen: fullscreen,
                isFocused: isFocused,
                isVisible: !minimized && (cgID.flatMap { visibleCGWindowIDs?.contains($0) } ?? true)
            )
        )
    }

    /// Apply a `PlacementPlan` with strict per-PID serialization across the 8-stripe queue pool,
    /// ensuring same-PID placements (multi-window or live SplitDivider resizes) never overlap or
    /// interleave Chromium `AXEnhancedUserInterface` toggles.
    @discardableResult
    public func applyAsync(plan: PlacementPlan) async -> [(WindowID, CGRect, CGRect, Bool)] {
        guard !plan.placements.isEmpty else { return [] }
        // Group placements by PID so every PID runs strictly serialized on its own stripe.
        var grouped: [pid_t: [WindowPlacement]] = [:]
        var pidOrder: [pid_t] = []
        for p in plan.placements {
            let pid = p.windowID.pid
            if grouped[pid] == nil { pidOrder.append(pid) }
            grouped[pid, default: []].append(p)
        }
        var results: [(WindowID, CGRect, CGRect, Bool)] = []
        for pid in pidOrder {
            let batch = grouped[pid] ?? []
            let subPlan = PlacementPlan(generation: plan.generation, placements: batch, resolvedLayout: plan.resolvedLayout)
            let part = await runForApp(pid: pid) {
                AXExecutor.shared.apply(plan: subPlan)
            }
            results.append(contentsOf: part)
        }
        return results
    }

    /// Apply a `PlacementPlan` synchronously (caller must already be on the target PID's stripe queue).
    /// Verifies Chromium EUI restoration via readback and verifies frame change before reporting success.
    @discardableResult
    public func apply(plan: PlacementPlan) -> [(WindowID, CGRect, CGRect, Bool)] {
        var verified: [(WindowID, CGRect, CGRect, Bool)] = []
        for placement in plan.placements {
            let (el, _) = resolveElement(for: placement.windowID)
            guard let el else { continue }
            let initialFrame = readFrame(of: el)
            let appEl = makeAppElement(pid: placement.windowID.pid)

            let hadEUI = readBoolAttribute(appEl, "AXEnhancedUserInterface") == true
            var disabledEUI = false
            if hadEUI {
                disabledEUI = (AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) == .success)
            }

            let target = placement.targetFrame
            writeSize(target.size, to: el)
            writePosition(target.origin, to: el)
            writeSize(target.size, to: el)
            let after = readFrame(of: el)

            // Restore Chromium EUI and verify with readback after both attempts.
            var euiRestored = true
            if disabledEUI {
                _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                if readBoolAttribute(appEl, "AXEnhancedUserInterface") != true {
                    _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                    euiRestored = (readBoolAttribute(appEl, "AXEnhancedUserInterface") == true)
                }
            }

            guard euiRestored, let before = initialFrame, let after else { continue }
            let changed = abs(after.minX - before.minX) > 2
                || abs(after.minY - before.minY) > 2
                || abs(after.width - before.width) > 2
                || abs(after.height - before.height) > 2
            let closeToTarget = abs(after.minX - target.minX) <= 24
                && abs(after.minY - target.minY) <= 24
                && abs(after.width - target.width) <= 24
                && abs(after.height - target.height) <= 24
            if changed || closeToTarget {
                verified.append((placement.windowID, before, after, placement.isMaximize && changed))
            }
        }
        return verified
    }

    /// Execute a non-geometric window/app command.
    @discardableResult
    public func execute(_ command: WindowCommand) -> Bool {
        switch command {
        case .close(let id):
            let (el, _) = resolveElement(for: id)
            guard let el else { return false }
            var btnRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXCloseButtonAttribute as CFString, &btnRef) == .success,
                  let btn = btnRef, CFGetTypeID(btn) == AXUIElementGetTypeID() else {
                return false
            }
            let closeBtn = btn as! AXUIElement
            AXUIElementSetMessagingTimeout(closeBtn, timeoutSeconds)
            return AXUIElementPerformAction(closeBtn, kAXPressAction as CFString) == .success

        case .minimize(let id):
            let (el, _) = resolveElement(for: id)
            guard let el else { return false }
            return AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success

        case .unminimize(let id):
            let (el, _) = resolveElement(for: id)
            guard let el else { return false }
            let err = AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            guard err == .success else { return false }
            return focus(windowElement: el, pid: id.pid)

        case .focus(let id):
            let (el, _) = resolveElement(for: id)
            guard let el else {
                if let app = NSRunningApplication(processIdentifier: id.pid) {
                    return app.activate(options: [.activateAllWindows])
                }
                return false
            }
            _ = AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            return focus(windowElement: el, pid: id.pid)

        case .toggleNativeFullscreen(let id):
            let (el, _) = resolveElement(for: id)
            guard let el else { return false }
            let cur = readBoolAttribute(el, "AXFullScreen") ?? false
            return AXUIElementSetAttributeValue(el, "AXFullScreen" as CFString, (!cur) as CFBoolean) == .success

        case .quitApp(let appID):
            return NSRunningApplication(processIdentifier: appID.pid)?.terminate() ?? false

        case .hideApp(let appID):
            return NSRunningApplication(processIdentifier: appID.pid)?.hide() ?? false

        case .hideOtherApps(let except):
            var any = false
            for app in WindowIndex.shared.regularRunningApps() where app.processIdentifier != except.pid && !app.isHidden {
                if app.hide() { any = true }
            }
            return any

        case .toggleHideAll:
            return false
        }
    }

    /// Thread-safe titlebar check using an immutable exclusion/fullscreen snapshot passed from MainActor.
    public func titlebarWindowAt(
        point: CGPoint,
        displays: DisplaySnapshot,
        excludedBundleIDs: Set<String> = SettingsStore.shared.excludedBundleIDSet(for: .trackFlow),
        excludeFullscreen: Bool = SettingsStore.shared.config.excludeFullscreen
    ) -> (window: WindowDescriptor, titlebarRect: CGRect)? {
        guard let top = WindowIndex.shared.windowAt(point: point, displays: displays),
              let f = top.frame else { return nil }
        guard !excludedBundleIDs.contains(top.owner.bundleID) else { return nil }
        if excludeFullscreen && top.state.isFullscreen { return nil }

        let titlebarRect = CGRect(
            x: f.minX + 76,
            y: f.minY,
            width: max(0, f.width - 92),
            height: min(38, f.height)
        )
        guard !titlebarRect.isEmpty && titlebarRect.contains(point) else { return nil }
        return (top, titlebarRect)
    }

    /// Distinguish whether a window still exists, truly disappeared, or timed out on AX IPC.
    public func checkWindowExistence(_ id: WindowID) -> WindowExistence {
        let (el, timedOut) = resolveElement(for: id)
        if timedOut { return .timedOut }
        return el != nil ? .exists : .missing
    }

    public func windowStillExists(_ id: WindowID) -> Bool {
        checkWindowExistence(id) != .missing
    }

    public func readFrame(of window: AXUIElement) -> CGRect? {
        let attrs: [CFString] = [kAXPositionAttribute as CFString, kAXSizeAttribute as CFString]
        var valuesRef: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, attrs as CFArray, [], &valuesRef) == .success,
              let values = valuesRef as? [AnyObject], values.count == 2 else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard CFGetTypeID(values[0]) == AXValueGetTypeID(),
              CFGetTypeID(values[1]) == AXValueGetTypeID(),
              AXValueGetValue(values[0] as! AXValue, .cgPoint, &pt),
              AXValueGetValue(values[1] as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    private func cacheHandle(_ el: AXUIElement, for id: WindowID) {
        handleLock.lock()
        if axElementCache.count > 256 {
            axElementCache.removeAll(keepingCapacity: true)
        }
        axElementCache[id] = el
        handleLock.unlock()
    }

    private func focus(windowElement: AXUIElement, pid: pid_t) -> Bool {
        _ = AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString)
        _ = AXUIElementSetAttributeValue(windowElement, kAXMainAttribute as CFString, kCFBooleanTrue)
        if let app = NSRunningApplication(processIdentifier: pid) {
            return app.activate(options: [])
        }
        return true
    }

    private func makeAppElement(pid: pid_t) -> AXUIElement {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, timeoutSeconds)
        return el
    }

    private func writePosition(_ point: CGPoint, to el: AXUIElement) {
        var p = point
        if let val = AXValueCreate(.cgPoint, &p) {
            AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, val)
        }
    }

    private func writeSize(_ size: CGSize, to el: AXUIElement) {
        var s = size
        if let val = AXValueCreate(.cgSize, &s) {
            AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, val)
        }
    }

    func isMinimized(_ id: WindowID) -> Bool {
        guard let element = resolveElement(for: id).element else { return false }
        return readBoolAttribute(element, kAXMinimizedAttribute as String) == true
    }

    private func readBoolAttribute(_ el: AXUIElement, _ attr: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? Bool
    }
}

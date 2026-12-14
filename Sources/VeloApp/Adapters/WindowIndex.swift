import Cocoa
import CoreGraphics
import VeloCore

extension NSRunningApplication: @retroactive RunningAppInfo {}

/// Fast off-tap window & running-application index backed by CGWindowListCopyWindowInfo.
/// Never invoke from the CGEventTap thread.
public final class WindowIndex: @unchecked Sendable {
    public static let shared = WindowIndex()

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var appLaunchEpochs: [pid_t: Int64] = [:]

    private init() {}

    /// Enumerate on-screen normal-layer windows (Quartz coordinates), ordered front-to-back.
    public func visibleWindows(
        displays: DisplaySnapshot,
        excludingOwnPID: Bool = true
    ) -> [WindowDescriptor] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        // AppKit allows background reads of runningApplications and individual
        // app properties. Resolve focus from the same list without a main-queue hop.
        let apps = NSWorkspace.shared.runningApplications
        let runningApps = RunningAppIndex.byPID(apps)
        let frontPID = apps.first(where: { $0.isActive })?.processIdentifier

        lock.lock()
        generation &+= 1
        let gen = generation
        lock.unlock()

        var out: [WindowDescriptor] = []
        out.reserveCapacity(rawList.count)

        for entry in rawList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid > 0 else { continue }
            if excludingOwnPID && pid == ownPID { continue }
            guard let cgID = entry[kCGWindowNumber as String] as? CGWindowID else { continue }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 60, bounds.height >= 40 else { continue }

            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
            if alpha <= 0.01 { continue }

            let app = runningApps[pid]
            let bundleID = app?.bundleIdentifier ?? (entry[kCGWindowOwnerName as String] as? String ?? "pid-\(pid)")
            let epoch = launchEpoch(for: pid, app: app)
            let title = entry[kCGWindowName as String] as? String
            let displayID = displays.display(for: bounds)?.id

            let owner = AppInstanceID(pid: pid, bundleID: bundleID, launchEpochMS: epoch)
            out.append(WindowDescriptor(
                id: WindowID(cgWindowID: cgID, pid: pid),
                owner: owner,
                cgID: cgID,
                frame: bounds,
                title: title,
                displayID: displayID,
                capabilities: .standard,
                state: WindowState(
                    isMinimized: false,
                    isFullscreen: isApproximateFullscreen(bounds, on: displayID.flatMap { displays.display(withID: $0) }),
                    isFocused: pid == frontPID && out.first(where: { $0.owner.pid == pid }) == nil,
                    isVisible: true
                ),
                generation: gen
            ))
        }
        return out
    }

    /// Cheap single-window frame probe (off-tap only) for drag translation vs resize discrimination.
    public func frameForCGWindow(_ cgID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], cgID) as? [[String: Any]],
              let entry = list.first,
              let dict = entry[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }
        return CGRect(dictionaryRepresentation: dict)
    }

    /// Cheap single-window layer probe (off-tap only) to filter desktop/overlay layers (e.g., Finder desktop).
    public func layerForCGWindow(_ cgID: CGWindowID) -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], cgID) as? [[String: Any]],
              let entry = list.first else {
            return nil
        }
        return entry[kCGWindowLayer as String] as? Int
    }

    /// Topmost normal window containing Quartz `point` (off-tap only).
    public func windowAt(point: CGPoint, displays: DisplaySnapshot) -> WindowDescriptor? {
        visibleWindows(displays: displays).first { desc in
            guard let f = desc.frame else { return false }
            return f.contains(point)
        }
    }

    /// All regular running GUI apps in recent activation / Dock order (excluding self).
    public func regularRunningApps() -> [NSRunningApplication] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier > 0 && $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated
        }
    }

    public func appInstance(for app: NSRunningApplication) -> AppInstanceID {
        let pid = app.processIdentifier
        return AppInstanceID(
            pid: pid,
            bundleID: app.bundleIdentifier ?? app.localizedName ?? "pid-\(pid)",
            launchEpochMS: launchEpoch(for: pid, app: app)
        )
    }

    private func launchEpoch(for pid: pid_t, app: NSRunningApplication?) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        if let cached = appLaunchEpochs[pid] { return cached }
        let ms = Int64((app?.launchDate?.timeIntervalSince1970 ?? 0) * 1000)
        appLaunchEpochs[pid] = ms
        return ms
    }

    func isApproximateFullscreen(_ frame: CGRect, on display: DisplayInfo?) -> Bool {
        guard let d = display else { return false }
        return abs(frame.minX - d.bounds.minX) <= 2
            && abs(frame.minY - d.bounds.minY) <= 2
            && abs(frame.width - d.bounds.width) <= 2
            && abs(frame.height - d.bounds.height) <= 2
    }
}

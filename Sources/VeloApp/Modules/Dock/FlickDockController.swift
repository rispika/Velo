import Cocoa
import os
import VeloCore

/// Adds minimize and restore to native Dock clicks after the Dock handles mouse-up.
@MainActor
public final class FlickDockController {
    public static let shared = FlickDockController()

    private struct Target: Sendable {
        let app: NSRunningApplication
        let bundleID: String?
        let windows: [WindowDescriptor]
    }

    private struct PendingClick {
        let token: UInt64
        let timestamp: TimeInterval
        let frontmost: DockClickToggle.FrontmostApp?
        let hiddenPIDs: Set<pid_t>
        let dockZones: [CGRect]
        let previewFrame: CGRect?
        let lookup: Task<Target?, Never>
    }

    private let clickToken = OSAllocatedUnfairLock(initialState: UInt64(0))
    private var pendingClick: PendingClick?
    private var actionInFlight: Task<Void, Never>?
    private var records: [pid_t: DockClickToggle.Record] = [:]
    private var terminationObserver: NSObjectProtocol?
    private static let dockSettleSeconds: TimeInterval = 0.045

    private init() {}

    public func start() {
        guard terminationObserver == nil else { return }
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                _ = self?.records.removeValue(forKey: app.processIdentifier)
            }
        }
    }

    public func stop() {
        invalidateClick()
        if let terminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
        records.removeAll()
    }

    public func handleIntent(_ intent: TapIntent) {
        switch intent {
        case .mouseDown(let location, let modifiers, let timestamp, _):
            handleMouseDown(location: location, modifiers: modifiers, timestamp: timestamp)
        case .mouseUp(let location, let timestamp, _, let press):
            handleMouseUp(location: location, timestamp: timestamp, press: press)
        case .tapDisabledReset:
            invalidateClick()
        default:
            break
        }
    }

    @discardableResult
    private func invalidateClick() -> UInt64 {
        pendingClick?.lookup.cancel()
        pendingClick = nil
        return clickToken.withLock { token in
            token &+= 1
            return token
        }
    }

    private func handleMouseDown(location: CGPoint, modifiers: InputModifiers, timestamp: TimeInterval) {
        let token = invalidateClick()
        guard SettingsStore.shared.config.flickDockEnabled, modifiers.isEmpty else { return }
        let dockZones = DisplayCache.shared.dockHoverZones()
        let previewFrame = previewHitFrame
        guard DockClickToggle.contains(location, in: dockZones, excluding: previewFrame) else { return }

        let workspace = NSWorkspace.shared
        let frontmost = workspace.frontmostApplication.map {
            DockClickToggle.FrontmostApp(
                pid: $0.processIdentifier, bundleID: $0.bundleIdentifier,
                isRegular: $0.activationPolicy == .regular, isHidden: $0.isHidden
            )
        }
        // Dock may unhide a background app before its AX tile lookup has returned.
        let hiddenPIDs = Set(workspace.runningApplications.lazy.filter(\.isHidden).map(\.processIdentifier))
        let displays = DisplayCache.shared.snapshot
        let currentToken = clickToken
        let lookup = Task<Target?, Never> {
            let (item, visibleIDs) = await AXExecutor.shared.run { () -> (DockHoveredItem?, Set<CGWindowID>) in
                guard currentToken.withLock({ $0 == token }) else { return (nil, []) }
                // Sample on-screen windows early, before a native Dock restore can make them visible.
                let visibleIDs = Set(WindowIndex.shared.visibleWindows(displays: displays).compactMap(\.cgID))
                let item = DockInspector.shared.itemAt(quartzPoint: location, runningApplicationsOnly: true)
                return (item, visibleIDs)
            }
            guard currentToken.withLock({ $0 == token }),
                  let item, let pid = item.runningPID,
                  !SettingsStore.shared.isExcluded(bundleID: item.bundleID, in: .dock),
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
            return await AXExecutor.shared.runForApp(pid: pid) {
                guard currentToken.withLock({ $0 == token }), !app.isTerminated else { return nil }
                let windows = AXExecutor.shared.windows(
                    for: app, displays: displays, standardOnly: true, visibleCGWindowIDs: visibleIDs
                )
                return Target(app: app, bundleID: item.bundleID, windows: windows)
            }
        }
        pendingClick = PendingClick(
            token: token, timestamp: timestamp, frontmost: frontmost, hiddenPIDs: hiddenPIDs,
            dockZones: dockZones, previewFrame: previewFrame, lookup: lookup
        )
    }

    private var previewHitFrame: CGRect? {
        DockPreviewController.shared.panelFrameQuartz?.insetBy(dx: -4, dy: -4)
    }

    private func handleMouseUp(location: CGPoint, timestamp: TimeInterval, press: DockClickToggle.LeftPress?) {
        guard let click = pendingClick else { return }
        guard SettingsStore.shared.config.flickDockEnabled, let press, press.timestamp == click.timestamp,
              press.isClick(releasedAt: location, timestamp: timestamp, dockZones: click.dockZones,
                            previewFrameAtDown: click.previewFrame, previewFrameAtUp: previewHitFrame) else {
            invalidateClick()
            return
        }
        pendingClick = nil
        DockPreviewController.shared.dismissForDockClick(at: location)
        Task {
            await finishClick(click, releasedAt: timestamp)
        }
    }

    private func isCurrent(_ token: UInt64) -> Bool {
        clickToken.withLock { $0 == token } && SettingsStore.shared.config.flickDockEnabled
    }

    private func finishClick(_ click: PendingClick, releasedAt timestamp: TimeInterval) async {
        guard let target = await click.lookup.value, isCurrent(click.token) else { return }

        // Allow the native Dock click to finish and any earlier effect to publish its window IDs.
        let remaining = timestamp + Self.dockSettleSeconds - ProcessInfo.processInfo.systemUptime
        if remaining > 0 {
            try? await Task.sleep(for: .seconds(remaining))
        }
        await actionInFlight?.value
        guard isCurrent(click.token), !target.app.isTerminated else { return }

        let pid = target.app.processIdentifier
        let record = records[pid] ?? DockClickToggle.Record()
        let decision = DockClickToggle.decide(
            isClick: true, clickedPID: pid, clickedBundleID: target.bundleID, frontmost: click.frontmost,
            wasHidden: click.hiddenPIDs.contains(pid), windows: target.windows, record: record
        )
        switch decision {
        case .ignore:
            return
        case .passThrough:
            records.removeValue(forKey: pid)
        case .minimize, .restore:
            actionInFlight = Task {
                await apply(decision, to: target.app, token: click.token)
                actionInFlight = nil
            }
        }
    }

    private func apply(_ decision: DockClickToggle.Decision, to app: NSRunningApplication, token: UInt64) async {
        guard isCurrent(token), !app.isTerminated else { return }
        let pid = app.processIdentifier
        switch decision {
        case .minimize(let windowIDs, let fallbackToHide):
            let minimized = await execute(windowIDs, on: app, token: token, command: WindowCommand.minimize)
            guard !app.isTerminated, terminationObserver != nil else { return }
            var record = records[pid] ?? DockClickToggle.Record()
            if !minimized.isEmpty {
                record.minimizedByDockClick = minimized
                record.hiddenByDockClick = false
            } else if fallbackToHide && isCurrent(token) && app.hide() {
                record.hiddenByDockClick = true
            }
            save(record, for: pid)
        case .restore(let windowIDs, let unhide):
            var record = records[pid] ?? DockClickToggle.Record()
            if unhide, !app.isHidden || app.unhide() {
                record.hiddenByDockClick = false
            }
            let restored = await execute(windowIDs, on: app, token: token, command: WindowCommand.unminimize)
            guard !app.isTerminated, terminationObserver != nil else { return }
            record.minimizedByDockClick.removeAll { restored.contains($0) }
            save(record, for: pid)
            if isCurrent(token) {
                app.activate(options: [.activateAllWindows])
            }
        default:
            break
        }
    }

    private func execute(
        _ windowIDs: [WindowID], on app: NSRunningApplication, token: UInt64,
        command: @escaping @Sendable (WindowID) -> WindowCommand
    ) async -> [WindowID] {
        guard !windowIDs.isEmpty else { return [] }
        let currentToken = clickToken
        return await AXExecutor.shared.runForApp(pid: app.processIdentifier) {
            var succeeded: [WindowID] = []
            for id in windowIDs {
                guard currentToken.withLock({ $0 == token }), !app.isTerminated else { break }
                if AXExecutor.shared.execute(command(id)) { succeeded.append(id) }
            }
            return succeeded
        }
    }

    private func save(_ record: DockClickToggle.Record, for pid: pid_t) {
        if record.minimizedByDockClick.isEmpty && !record.hiddenByDockClick {
            records.removeValue(forKey: pid)
        } else {
            records[pid] = record
        }
    }
}

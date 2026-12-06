import Cocoa
import VeloCore

/// Flick Dock: click the frontmost app's Dock icon to hide it, click again to restore.
@MainActor
public final class FlickDockController {
    public static let shared = FlickDockController()

    private var flickHiddenPID: pid_t?

    private init() {}

    public func handleMouseDown(location: CGPoint, modifiers: InputModifiers) {
        guard SettingsStore.shared.config.flickDockEnabled,
              !modifiers.contains(.control) else {
            return
        }

        let zones = DisplayCache.shared.dockHoverZones()
        guard zones.contains(where: { $0.contains(location) }) else { return }

        // Ignore clicks landing on the Dock Preview panel itself.
        if let frame = DockPreviewController.shared.panelFrameQuartz,
           frame.insetBy(dx: -4, dy: -4).contains(location) {
            return
        }

        // Snapshot the frontmost app synchronously BEFORE the async Dock AX lookup,
        // so a focus change mid-flight cannot redirect the hide/restore.
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.activationPolicy == .regular else { return }
        let frontPID = front.processIdentifier
        let frontBundleID = front.bundleIdentifier

        let point = location
        Task { @MainActor [weak self] in
            guard let self else { return }
            let item = await AXExecutor.shared.run {
                DockInspector.shared.itemAt(quartzPoint: point)
            }
            guard let pid = item?.runningPID else { return }

            if self.flickHiddenPID == pid {
                self.flickHiddenPID = nil
                guard let app = NSRunningApplication(processIdentifier: pid) else { return }
                app.unhide()
                app.activate(options: [.activateAllWindows])
                return
            }

            // Only the snapshotted frontmost app is eligible; reject mismatched
            // bundle IDs so an ambiguous Dock tile can never hide the wrong app.
            guard pid == frontPID else { return }
            if let itemBundleID = item?.bundleID,
               let frontBundleID,
               itemBundleID != frontBundleID {
                return
            }
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isHidden else { return }
            if app.hide() {
                self.flickHiddenPID = pid
            }
        }
    }
}

import Cocoa
import VeloCore

/// AppKit keeps delivering dragged/up to the original card outside its panel.
@MainActor
final class PreviewDrag {
    static let shared = PreviewDrag()
    private var start: CGPoint?
    private var dragging = false
    private var timeout: Task<Void, Never>?
    var tracking: Bool { start != nil }

    private var location: CGPoint {
        ScreenGeometry.appKitToQuartz(NSEvent.mouseLocation, appKitFlipY: DisplayCache.shared.snapshot.appKitFlipY)
    }

    func begin() {
        cancel()
        start = location
        timeout = Task {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            cancel()
            DockPreviewController.shared.hide()
            CommandTabPlusController.shared.dismiss()
        }
        DockPreviewController.shared.pauseForDrag()
        DragSnapCoordinator.shared.cancelForPreview()
    }

    func move(_ window: WindowDescriptor) {
        let point = location
        guard let start, dragging || hypot(start.x - point.x, start.y - point.y) > 8 else { return }
        dragging = true
        guard !SafeModeController.shared.protects(window),
              !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID, in: .snapping),
              let target = DropSnapPlanner.resolve(window: window, point: point, displays: DisplayCache.shared.snapshot,
                  visible: [], gap: CGFloat(SettingsStore.shared.config.snapMargin))?.plan.placements.first
        else { FootprintOverlay.shared.hide(); return }
        FootprintOverlay.shared.show(quartzFrame: target.targetFrame, animated: false)
    }

    func cancel() {
        timeout?.cancel()
        timeout = nil
        if dragging { FootprintOverlay.shared.hide() }
        start = nil
        dragging = false
    }

    func end(_ window: WindowDescriptor, click: () -> Void) {
        guard tracking else { return }
        let drop = dragging, point = location
        cancel()
        guard drop else { click(); return }
        DockPreviewController.shared.hide()
        CommandTabPlusController.shared.dismiss()
        let snapshot = DisplayCache.shared.snapshot
        Task {
            let visible = await AXExecutor.shared.run { WindowIndex.shared.visibleWindows(displays: snapshot) }
            let excluded = SettingsStore.shared.excludedBundleIDSet(for: .snapping)
            let safe = SafeModeController.shared
            guard !excluded.contains(window.owner.bundleID), !safe.protects(window),
                  snapshot.displays == DisplayCache.shared.snapshot.displays,
                  let result = DropSnapPlanner.resolve(window: window, point: point, displays: snapshot,
                    visible: visible.filter { !excluded.contains($0.owner.bundleID) && !safe.protects($0)
                        && !PowerController.shared.isStashed($0.id) },
                    gap: CGFloat(SettingsStore.shared.config.snapMargin)) else { return }
            NSRunningApplication(processIdentifier: window.owner.pid)?.unhide()
            await WindowEngine.shared.executeCommand(.focus(window.id))
            guard !safe.protects(window) else { return }
            await WindowEngine.shared.commit(plan: result.plan, byDivider: !result.groupIDs.isEmpty)
        }
    }
}

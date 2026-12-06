import Cocoa
import CoreGraphics
import VeloCore

/// Event-driven O(1) multi-display topology cache.
/// Converts NSScreen geometries into Quartz Global Coordinates ONCE on topology/space change.
@MainActor
public final class DisplayCache {
    public static let shared = DisplayCache()
    public static let didChangeNotification = Notification.Name("Velo.DisplayCache.didChange")

    public private(set) var snapshot: DisplaySnapshot = .empty
    private var generation: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    private init() {
        refresh()
        let nc = NotificationCenter.default
        let wnc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        observers.append(wnc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        observers.append(nc.addObserver(forName: SettingsStore.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
    }

    /// Rebuilds the immutable `DisplaySnapshot`. Safe to call off-tap at interaction start or screen change.
    @discardableResult
    public func refresh() -> DisplaySnapshot {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            generation &+= 1
            snapshot = DisplaySnapshot(generation: generation, primaryID: 0, appKitFlipY: 0, displays: [])
            return snapshot
        }

        let primaryID = CGMainDisplayID()
        let primaryScreen = screens.first { screenDisplayID($0) == primaryID } ?? screens[0]
        let flipY = primaryScreen.frame.height

        let dockPrefs = UserDefaults(suiteName: "com.apple.dock")
        let dockOrientation = dockPrefs?.string(forKey: "orientation") ?? "bottom"
        let dockEdge: DockEdge = switch dockOrientation {
        case "left": .left
        case "right": .right
        case "bottom": .bottom
        default: .bottom
        }

        let wmPrefs = UserDefaults(suiteName: "com.apple.WindowManager")
        let stageManagerEnabled = wmPrefs?.bool(forKey: "GloballyEnabled") ?? false
        let stageManagerHidden = wmPrefs?.bool(forKey: "AutoHide") ?? false
        let respectStageManager = SettingsStore.shared.config.respectStageManager

        var infos: [DisplayInfo] = []
        infos.reserveCapacity(screens.count)

        for screen in screens {
            let did = screenDisplayID(screen)
            let uuid = displayUUID(for: did)
            let boundsQ = ScreenGeometry.appKitToQuartz(screen.frame, appKitFlipY: flipY)
            let visibleQ = ScreenGeometry.appKitToQuartz(screen.visibleFrame, appKitFlipY: flipY)
            let insets = screen.safeAreaInsets
            let safeQ = CGRect(
                x: boundsQ.minX + insets.left,
                y: boundsQ.minY + insets.top,
                width: max(1, boundsQ.width - insets.left - insets.right),
                height: max(1, boundsQ.height - insets.top - insets.bottom)
            )
            let auxLeft = screen.auxiliaryTopLeftArea.map { ScreenGeometry.appKitToQuartz($0, appKitFlipY: flipY) }
            let auxRight = screen.auxiliaryTopRightArea.map { ScreenGeometry.appKitToQuartz($0, appKitFlipY: flipY) }

            let (workQ, smSide) = ScreenGeometry.computeWorkArea(
                bounds: boundsQ,
                visibleFrame: visibleQ,
                respectStageManager: respectStageManager,
                stageManagerEnabled: stageManagerEnabled,
                stageManagerStripHidden: stageManagerHidden,
                dockEdge: dockEdge
            )

            infos.append(DisplayInfo(
                id: did,
                uuid: uuid,
                bounds: boundsQ,
                visibleFrame: visibleQ,
                workArea: workQ,
                safeFrame: safeQ,
                auxiliaryTopLeft: auxLeft,
                auxiliaryTopRight: auxRight,
                backingScale: screen.backingScaleFactor,
                dockEdge: dockEdge,
                stageManagerSide: smSide,
                isPrimary: did == primaryID
            ))
        }

        generation &+= 1
        snapshot = DisplaySnapshot(
            generation: generation,
            primaryID: primaryID,
            appKitFlipY: flipY,
            displays: infos
        )
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        return snapshot
    }

    /// Reads current macOS Dock Lock prerequisites from system preferences.
    public func readDockLockPrerequisites() -> DockLockPrerequisites {
        let dockPrefs = UserDefaults(suiteName: "com.apple.dock")
        let orientation = dockPrefs?.string(forKey: "orientation") ?? "bottom"
        let autoHide = dockPrefs?.bool(forKey: "autohide") ?? false
        let spacesPrefs = UserDefaults(suiteName: "com.apple.spaces")
        // spans-displays == false (default) means "Displays have separate Spaces" is ON.
        let spansDisplays = spacesPrefs?.bool(forKey: "spans-displays") ?? false
        return DockLockPrerequisites(
            dockAtBottom: orientation == "bottom",
            autoHideDisabled: !autoHide,
            separateSpacesEnabled: !spansDisplays
        )
    }

    /// Approximate Dock hover strips (Quartz) for fast tap-thread prefiltering.
    public func dockHoverZones() -> [CGRect] {
        let snap = snapshot
        return snap.displays.map { d in
            switch d.dockEdge {
            case .left:
                let w = max(64, d.visibleFrame.minX - d.bounds.minX + 18)
                return CGRect(x: d.bounds.minX, y: d.bounds.minY, width: w, height: d.bounds.height)
            case .right:
                let w = max(64, d.bounds.maxX - d.visibleFrame.maxX + 18)
                return CGRect(x: d.bounds.maxX - w, y: d.bounds.minY, width: w, height: d.bounds.height)
            case .bottom, .unknown:
                let h = max(72, d.bounds.maxY - d.visibleFrame.maxY + 20)
                return CGRect(x: d.bounds.minX, y: d.bounds.maxY - h, width: d.bounds.width, height: h)
            }
        }
    }

    private func screenDisplayID(_ screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    private func displayUUID(for id: CGDirectDisplayID) -> String {
        guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else {
            return "display-\(id)"
        }
        return (CFUUIDCreateString(nil, cfUUID) as String?) ?? "display-\(id)"
    }
}

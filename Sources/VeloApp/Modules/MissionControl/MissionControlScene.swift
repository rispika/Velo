import ApplicationServices
import Cocoa
import VeloCore

/// Off-main snapshot of the system's exposé surfaces and thumbnail geometry.
struct MissionControlScene: Sendable, Equatable {
    struct Target: Sendable {
        let window: WindowDescriptor
        let frame: CGRect
    }

    private let thumbnails: [MissionControlHitTesting.Thumbnail]
    private let thumbnailOwnerPID: pid_t?
    private let backdropDisplays: Set<CGDirectDisplayID>
    private let owners: [pid_t: String]

    static func read(displays: DisplaySnapshot) -> MissionControlScene? {
        guard !displays.displays.isEmpty else { return nil }
        // macOS 27 puts mc.display and its thumbnails in WindowManager. Earlier releases use the Dock.
        var owners: [pid_t: String] = [:]
        var hasAXScene = false
        var thumbnails: [MissionControlHitTesting.Thumbnail] = []
        var thumbnailOwnerPID: pid_t?
        let canReadAX = AXIsProcessTrusted()
        for bundleID in ["com.apple.WindowManager", "com.apple.dock"] {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                let pid = app.processIdentifier
                owners[pid] = bundleID
                if canReadAX, thumbnails.isEmpty, let scene = readAccessibilityScene(pid: pid) {
                    hasAXScene = true
                    thumbnails = scene
                    if !scene.isEmpty { thumbnailOwnerPID = pid }
                }
            }
        }
        if !thumbnails.isEmpty {
            return Self(thumbnails: thumbnails, thumbnailOwnerPID: thumbnailOwnerPID, backdropDisplays: [], owners: owners)
        }

        let backdropDisplays = Self.backdropDisplays(owners: owners, displays: displays.displays)
        guard hasAXScene || !backdropDisplays.isEmpty else { return nil }
        return Self(thumbnails: [], thumbnailOwnerPID: nil, backdropDisplays: backdropDisplays, owners: owners)
    }

    private static func backdropDisplays(owners: [pid_t: String], displays: [DisplayInfo]) -> Set<CGDirectDisplayID> {
        let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var backdropDisplays = Set<CGDirectDisplayID>()
        for entry in entries {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 18,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, let owner = owners[pid],
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { continue }
            for display in displays where MissionControlHitTesting.isBackdrop(
                ownerBundleID: owner, layer: layer, frame: frame, displayBounds: display.bounds
            ) {
                backdropDisplays.insert(display.id)
            }
        }
        return backdropDisplays
    }

    func target(at point: CGPoint, displays: DisplaySnapshot) -> Target? {
        let thumbnail: MissionControlHitTesting.Thumbnail?
        if thumbnails.isEmpty {
            guard let display = displays.displays.first(where: {
                backdropDisplays.contains($0.id) && $0.bounds.contains(point)
            }), !Self.backdropDisplays(owners: owners, displays: [display]).isEmpty else { return nil }
            thumbnail = nil
        } else {
            let hits = thumbnails.filter { $0.frame.contains(point) }
            guard hits.count == 1 else { return nil }
            thumbnail = hits.first
        }
        // On macOS 27 WindowManager can put its own normal-layer highlight over a thumbnail.
        let candidates = WindowIndex.shared.visibleWindows(displays: displays).filter {
            owners[$0.owner.pid] == nil
        }
        guard let window = MissionControlHitTesting.window(at: point, thumbnail: thumbnail, candidates: candidates),
              let frame = thumbnail?.frame ?? window.frame else { return nil }
        return Target(window: window, frame: frame)
    }

    /// A new hover must not show an overlay from a cached tree after the overview exits.
    func hasLiveAccessibilityGroup() -> Bool {
        guard let thumbnailOwnerPID else { return true }
        return Self.readAccessibilityScene(pid: thumbnailOwnerPID, includeThumbnails: false) != nil
    }

    private static func readAccessibilityScene(
        pid: pid_t, includeThumbnails: Bool = true
    ) -> [MissionControlHitTesting.Thumbnail]? {
        let elementLimit = 160
        let timeout: Float = 0.025
        let deadline = ProcessInfo.processInfo.systemUptime + 0.09
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        let attributes = ["AXRole", "AXIdentifier", "AXSubrole", "AXPosition", "AXSize", "wid"] as CFArray
        var pending = children(of: app, limit: elementLimit).map { ($0, false, false) }
        var index = 0
        var hasScene = false
        var thumbnails: [MissionControlHitTesting.Thumbnail] = []

        while index < pending.count, ProcessInfo.processInfo.systemUptime < deadline {
            let (element, insideScene, insideWindows) = pending[index]
            index += 1
            AXUIElementSetMessagingTimeout(element, timeout)
            var valuesRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &valuesRef) == .success,
                  let values = valuesRef as? [AnyObject], values.count == 6 else { continue }
            let role = values[0] as? String
            let identifier = values[1] as? String
            let id = identifier?.lowercased() ?? ""
            if role == "AXGroup" || (insideScene && role == "AXList" && id == "mc.windows") {
                let sceneGroup = MissionControlHitTesting.isSceneGroup(
                    role: role, identifier: identifier, subrole: values[2] as? String
                )
                if sceneGroup, !includeThumbnails { return [] }
                hasScene = hasScene || sceneGroup
                guard (sceneGroup || insideScene), id != "mc.spaces", !id.hasPrefix("mc.spaces.") else { continue }
                let windows = insideWindows || id == "mc.windows" || id == "appexpose.windows"
                pending.append(contentsOf: children(of: element, limit: elementLimit - pending.count).map {
                    ($0, true, windows)
                })
            } else if insideScene, role == "AXButton" || role == "AXWindow" {
                let rawID = (values[5] as? NSNumber)?.int64Value
                let windowID = rawID.flatMap { $0 > 0 ? CGWindowID(exactly: $0) : nil }
                let bundleID = identifier.flatMap(thumbnailBundleID)
                guard insideWindows || windowID != nil || bundleID != nil,
                      CFGetTypeID(values[3]) == AXValueGetTypeID(),
                      CFGetTypeID(values[4]) == AXValueGetTypeID() else { continue }
                var position = CGPoint.zero
                var size = CGSize.zero
                guard AXValueGetValue(values[3] as! AXValue, .cgPoint, &position),
                      AXValueGetValue(values[4] as! AXValue, .cgSize, &size),
                      position.x.isFinite, position.y.isFinite, size.width.isFinite, size.height.isFinite,
                      size.width > 0, size.height > 0 else { continue }
                thumbnails.append(.init(frame: CGRect(origin: position, size: size), windowID: windowID, bundleID: bundleID))
            }
        }
        return hasScene ? thumbnails : nil
    }

    private static func children(of element: AXUIElement, limit: Int) -> [AXUIElement] {
        guard limit > 0 else { return [] }
        var values: CFArray?
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, limit, &values) == .success else {
            return []
        }
        return values as? [AXUIElement] ?? []
    }

    private static func thumbnailBundleID(_ identifier: String) -> String? {
        guard let separator = identifier.range(of: ".space.", options: .backwards),
              UInt64(identifier[separator.upperBound...]) != nil else { return nil }
        let bundleID = identifier[..<separator.lowerBound]
        return bundleID.contains(".") ? String(bundleID) : nil
    }
}

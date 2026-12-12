import CoreGraphics
import Foundation

public enum MissionControlHitTesting {
    public struct Thumbnail: Sendable, Equatable {
        public let frame: CGRect
        public let windowID: CGWindowID?
        public let bundleID: String?

        public init(frame: CGRect, windowID: CGWindowID? = nil, bundleID: String? = nil) {
            self.frame = frame
            self.windowID = windowID
            self.bundleID = bundleID
        }
    }

    public static func isSceneGroup(role: String?, identifier: String?, subrole: String?) -> Bool {
        guard role == "AXGroup" else { return false }
        if subrole == "AXExposeGroup" || subrole == "AXMissionControl" { return true }
        guard let identifier = identifier?.lowercased() else { return false }
        return identifier == "mc" || identifier == "mc.display"
            || identifier == "appexpose" || identifier.hasPrefix("appexpose.")
    }

    /// Quartz fallback for the fullscreen exposé surface. Dock chrome and wallpaper are excluded by layer.
    public static func isBackdrop(ownerBundleID: String, layer: Int, frame: CGRect, displayBounds: CGRect) -> Bool {
        guard layer == 18, ownerBundleID == "com.apple.dock" || ownerBundleID == "com.apple.WindowManager",
              !displayBounds.isEmpty else { return false }
        let intersection = frame.intersection(displayBounds)
        guard !intersection.isNull else { return false }
        return intersection.width >= displayBounds.width * 0.9
            && intersection.height >= displayBounds.height * 0.9
    }

    /// With an AX thumbnail, require its window ID or a single strong geometry match.
    /// Without AX geometry, the caller must first verify a backdrop on this display.
    public static func window(
        at point: CGPoint,
        thumbnail: Thumbnail?,
        candidates: [WindowDescriptor]
    ) -> WindowDescriptor? {
        let matches = candidates.filter { candidate in
            guard let id = candidate.cgID, id != 0 else { return false }
            guard let thumbnail else { return candidate.frame?.contains(point) == true }
            if let bundleID = thumbnail.bundleID, candidate.owner.bundleID != bundleID { return false }
            if let windowID = thumbnail.windowID { return id == windowID }
            guard let frame = candidate.frame, !frame.isEmpty else { return false }
            let intersection = frame.intersection(thumbnail.frame)
            guard !intersection.isNull else { return false }
            let covered = intersection.width * intersection.height
            let union = frame.width * frame.height + thumbnail.frame.width * thumbnail.frame.height - covered
            return union > 0 && covered / union >= 0.85
        }
        return matches.count == 1 ? matches.first : nil
    }

    public static func closeDiscContains(_ point: CGPoint, in frame: CGRect) -> Bool {
        guard !frame.isEmpty else { return false }
        let dx = point.x - frame.midX
        let dy = point.y - frame.midY
        let radius = frame.width / 2
        return dx * dx + dy * dy <= radius * radius
    }
}

extension MissionControlHitTesting {
    public static func pollInterval(sceneDetected: Bool) -> TimeInterval {
        sceneDetected ? 0.20 : 2.0
    }
}

import CoreGraphics
import Foundation

public enum DockClickToggle {
    public static let maximumDisplacement: CGFloat = 14
    public static let maximumDuration: TimeInterval = 0.65

    /// The tap creates this value only for a left-button press in a Dock zone.
    public struct LeftPress: Sendable, Equatable {
        public let location: CGPoint
        public let timestamp: TimeInterval
        public private(set) var modifiers: InputModifiers
        private var peakDisplacement: CGFloat = 0

        public init(location: CGPoint, timestamp: TimeInterval, modifiers: InputModifiers = []) {
            self.location = location
            self.timestamp = timestamp
            self.modifiers = modifiers
        }

        public mutating func record(location: CGPoint, modifiers: InputModifiers) {
            peakDisplacement = max(peakDisplacement, hypot(location.x - self.location.x, location.y - self.location.y))
            self.modifiers.formUnion(modifiers)
        }

        public func isClick(
            releasedAt point: CGPoint,
            timestamp: TimeInterval,
            dockZones: [CGRect],
            previewFrameAtDown: CGRect?,
            previewFrameAtUp: CGRect?
        ) -> Bool {
            modifiers.isEmpty && peakDisplacement <= DockClickToggle.maximumDisplacement
                && hypot(point.x - location.x, point.y - location.y) <= DockClickToggle.maximumDisplacement
                && timestamp >= self.timestamp && timestamp <= self.timestamp + DockClickToggle.maximumDuration
                && DockClickToggle.contains(location, in: dockZones, excluding: previewFrameAtDown)
                && DockClickToggle.contains(point, in: dockZones, excluding: previewFrameAtUp)
        }
    }

    public static func contains(_ point: CGPoint, in dockZones: [CGRect], excluding previewFrame: CGRect?) -> Bool {
        dockZones.contains { $0.contains(point) } && previewFrame?.contains(point) != true
    }

    public struct FrontmostApp: Sendable, Equatable {
        public let pid: pid_t
        public let bundleID: String?
        public let isRegular: Bool
        public let isHidden: Bool

        public init(pid: pid_t, bundleID: String?, isRegular: Bool, isHidden: Bool) {
            self.pid = pid
            self.bundleID = bundleID
            self.isRegular = isRegular
            self.isHidden = isHidden
        }
    }

    public struct Record: Sendable, Equatable {
        public var minimizedByDockClick: [WindowID]
        public var hiddenByDockClick: Bool

        public init(minimizedByDockClick: [WindowID] = [], hiddenByDockClick: Bool = false) {
            self.minimizedByDockClick = minimizedByDockClick
            self.hiddenByDockClick = hiddenByDockClick
        }
    }

    public enum Decision: Sendable, Equatable {
        case minimize(windowIDs: [WindowID], fallbackToHide: Bool)
        case restore(windowIDs: [WindowID], unhide: Bool)
        case passThrough
        case ignore
    }

    public static func decide(
        isClick: Bool,
        clickedPID: pid_t?,
        clickedBundleID: String?,
        frontmost: FrontmostApp?,
        wasHidden: Bool,
        windows: [WindowDescriptor],
        record: Record = Record()
    ) -> Decision {
        guard isClick, let clickedPID, clickedPID > 0 else { return .ignore }

        let matchesFrontmost = clickedPID == frontmost?.pid
        if matchesFrontmost, let clickedBundleID, let frontmostBundleID = frontmost?.bundleID,
           clickedBundleID != frontmostBundleID {
            return .ignore
        }

        let wasFrontmostRegular = matchesFrontmost && frontmost?.isRegular == true
        let wasHidden = matchesFrontmost ? frontmost?.isHidden == true : wasHidden
        let visible = windows.filter { $0.state.isVisible && !$0.state.isMinimized && !$0.state.isFullscreen }
        let minimized = windows.filter { $0.state.isMinimized && !$0.state.isFullscreen }.map(\.id)
        let recorded = windows.isEmpty ? record.minimizedByDockClick : record.minimizedByDockClick.filter { minimized.contains($0) }

        if wasHidden || (windows.isEmpty && record.hiddenByDockClick) {
            let hasUnminimized = windows.contains { !$0.state.isMinimized }
            let toRestore = recorded.isEmpty && !hasUnminimized ? minimized : recorded
            return .restore(windowIDs: toRestore, unhide: true)
        }
        if !visible.isEmpty && !wasFrontmostRegular {
            return .passThrough
        }
        if !recorded.isEmpty {
            return .restore(windowIDs: recorded, unhide: false)
        }
        if !visible.isEmpty {
            return .minimize(windowIDs: visible.map(\.id), fallbackToHide: true)
        }
        if !minimized.isEmpty {
            return .restore(windowIDs: minimized, unhide: false)
        }
        return .passThrough
    }
}

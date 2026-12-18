import Foundation

public struct SnapGroup: Equatable, Sendable {
    public let screen: String
    public let members: [WindowDescriptor]

    public func commands(selected: WindowID, minimize: Bool) -> [WindowCommand] {
        let ids = members.map(\.id)
        guard ids.contains(selected) else { return [] }
        if minimize { return ids.map(WindowCommand.minimize) }
        // AX focus unminimizes. Raise the selected member last.
        return (ids.filter { $0 != selected } + [selected]).map(WindowCommand.focus)
    }

    public func profile(on displays: DisplaySnapshot) -> DisplayProfile {
        DisplayProfile(name: screen, displays: displays, windows: members)
    }

    public func restore(_ profile: DisplayProfile, on displays: DisplaySnapshot) -> PlacementPlan? {
        guard profile.name == screen, profile.entries.count == members.count,
              profile.entries.allSatisfy({ entry in
                  members.contains { $0.id == entry.window && $0.owner == entry.owner }
              }) else { return nil }
        return profile.plan(displays: displays, windows: members)
    }
}

/// Only verified placements enter the graph. A detached window must be snapped
/// again before it can take part, even if it drifts back to the old seam.
public struct SnapGroups: Sendable {
    public private(set) var tracked: [WindowID: WindowDescriptor] = [:]
    public private(set) var groups: [SnapGroup] = []
    public init() {}

    public func group(for id: WindowID) -> SnapGroup? {
        groups.first { $0.members.contains { $0.id == id } }
    }

    public mutating func dissolve(_ id: WindowID) {
        guard let group = group(for: id) else { return }
        groups.removeAll { $0 == group }
        for member in group.members { tracked[member.id] = nil }
    }

    public mutating func reconcile(live: [WindowDescriptor], placed: Set<WindowID>,
                                   displays: DisplaySnapshot, gap: CGFloat, offSpace: Set<WindowID> = []) {
        var next: [WindowID: WindowDescriptor] = [:]
        for w in live {
            guard let frame = w.frame, w.cgID != nil, !w.state.isFullscreen,
                  let display = displays.display(for: frame), display.workArea.intersects(frame) else { continue }
            if !placed.contains(w.id) {
                guard let old = tracked[w.id], old.owner == w.owner, let f = old.frame,
                      abs(f.minX - frame.minX) <= 3, abs(f.minY - frame.minY) <= 3,
                      abs(f.width - frame.width) <= 3, abs(f.height - frame.height) <= 3 else { continue }
            }
            // Preserve topology while minimized, without making a hidden window visible.
            next[w.id] = WindowDescriptor(id: w.id, owner: w.owner, cgID: w.cgID, frame: frame,
                                          displayID: display.id, state: WindowState(isVisible: true))
        }
        tracked = next
        groups = []
        for display in displays.displays {
            // Keep dormant placements tracked so returning to their Space restores the graph.
            let windows = next.values.filter {
                $0.displayID == display.id && !offSpace.contains($0.id)
            }.sorted { $0.id.rawValue < $1.id.rawValue }
            var components: [Set<WindowID>] = []
            for seam in SnapPlanner.detectSeams(on: display, windows: windows, gap: gap, tolerance: 4) {
                var ids = Set(seam.leftOrTopWindows + seam.rightOrBottomWindows + seam.quadWindows)
                components.removeAll { component in
                    guard !component.isDisjoint(with: ids) else { return false }
                    ids.formUnion(component)
                    return true
                }
                components.append(ids)
            }
            for ids in components where ids.count > 1 {
                let members = windows.filter { ids.contains($0.id) }
                // Overlapping alternative tiles cannot be raised together.
                guard !members.contains(where: { a in
                    members.contains { b in
                        a.id != b.id && a.frame!.insetBy(dx: 4, dy: 4).intersects(b.frame!)
                    }
                }) else { continue }
                groups.append(SnapGroup(screen: display.uuid, members: members))
            }
        }
    }
}

/// Shared with crash recovery. Both metadata fields are absent in pre-1.3 records.
public struct StashRecord: Codable, Sendable, Equatable {
    public let owner: AppInstanceID
    public let id: WindowID
    public let original: CGRect
    public let screen: String
    public let edge: StashEdge
    public let strip: CGRect
    public let groupID: String?
    public let safeModeProtected: Bool?

    public init?(window: WindowDescriptor, edge: StashEdge, display: DisplayInfo,
                 displays: DisplaySnapshot, groupID: String? = nil, protected: Bool = false) {
        guard window.cgID != nil, !window.state.isFullscreen, !window.state.isMinimized,
              let frame = window.frame, !frame.isEmpty, !display.workArea.isEmpty else { return nil }
        let tucked = edge.tucked(frame, in: display.workArea)
        guard !displays.displays.contains(where: { $0.id != display.id && $0.bounds.intersects(tucked) })
        else { return nil }
        owner = window.owner
        id = window.id
        original = frame
        screen = display.uuid
        self.edge = edge
        strip = tucked.intersection(display.workArea)
        self.groupID = groupID
        safeModeProtected = protected
    }
}

extension SnapGroup {
    public var id: String {
        members.map { "\($0.id.rawValue)-\($0.owner.launchEpochMS)" }.sorted().joined(separator: "/")
    }

    public func planDisplayTransfer(from source: DisplayInfo, to target: DisplayInfo,
                                    gap: CGFloat, generation: UInt64 = 0) -> PlacementPlan? {
        let a = source.workArea, b = target.workArea
        guard screen == source.uuid, target.id != source.id, !a.isEmpty, !b.isEmpty else { return nil }
        // Undo insets before normalizing. Round each shared boundary once, then
        // reapply the original gap in points, independent of display scale.
        let frames = members.compactMap(\.frame)
        func edge(_ v: CGFloat, horizontal: Bool, low: Bool) -> CGFloat {
            let start = horizontal ? a.minX : a.minY
            let size = horizontal ? a.width : a.height
            if low && v <= start + gap + 3 { return 0 }
            if !low && v >= start + size - gap - 3 { return 1 }
            // AX can round the two sides differently, especially at a T junction.
            // Collapse nearby opposing boundaries to a single shared center.
            let lows = frames.map { horizontal ? $0.minX : $0.minY }
            let highs = frames.map { horizontal ? $0.maxX : $0.maxY }
            let tolerance = max(gap, 8) + 4
            if let first = lows.filter({ abs($0 - v) <= tolerance }).min(),
               let last = highs.filter({ abs($0 - v) <= tolerance }).max() {
                return ((first + last) / 2 - start) / size
            }
            return (v - start + (low ? -gap : gap) / 2) / size
        }
        var placements: [WindowPlacement] = []
        for member in members {
            guard let f = member.frame else { return nil }
            let x = edge(f.minX, horizontal: true, low: true), y = edge(f.minY, horizontal: false, low: true)
            let norm = NormalizedRect(x: x, y: y, w: edge(f.maxX, horizontal: true, low: false) - x,
                                      h: edge(f.maxY, horizontal: false, low: false) - y)
            let left = (b.minX + norm.x * b.width).rounded() + (x == 0 ? gap : ceil(gap / 2))
            let top = (b.minY + norm.y * b.height).rounded() + (y == 0 ? gap : ceil(gap / 2))
            let right = (b.minX + norm.maxX * b.width).rounded() - (norm.maxX == 1 ? gap : floor(gap / 2))
            let bottom = (b.minY + norm.maxY * b.height).rounded() - (norm.maxY == 1 ? gap : floor(gap / 2))
            guard right - left >= 120, bottom - top >= 80 else { return nil }
            placements.append(WindowPlacement(windowID: member.id,
                targetFrame: CGRect(x: left, y: top, width: right - left, height: bottom - top),
                targetDisplayID: target.id, recordHistory: true))
        }
        return PlacementPlan(generation: generation, placements: placements)
    }
}

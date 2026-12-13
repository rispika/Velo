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

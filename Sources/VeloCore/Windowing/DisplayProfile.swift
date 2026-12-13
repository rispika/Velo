import Foundation

public extension DisplaySnapshot {
    func shouldRestore(after previous: [String], fromWake: Bool) -> Bool {
        !displays.isEmpty && (signature != previous || (fromWake && displays.count > 1))
    }

    var signature: [String] { Set(displays.map(\.uuid)).sorted() }
}

public struct DisplayProfile: Codable, Identifiable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        let owner: AppInstanceID
        let window: WindowID
        let title: String?
        let screen: String
        let rect: NormalizedRect
    }

    public let id: UUID
    public let name: String
    public let signature: [String]
    public let entries: [Entry]

    public init(name: String, displays: DisplaySnapshot, windows: [WindowDescriptor]) {
        id = UUID()
        self.name = name
        signature = displays.signature
        entries = windows.compactMap { window in
            guard !window.state.isFullscreen, let f = window.frame, !f.isEmpty,
                  let display = displays.display(for: f), !display.workArea.isEmpty else { return nil }
            let a = display.workArea
            return Entry(owner: window.owner, window: window.id, title: window.title, screen: display.uuid,
                         rect: NormalizedRect(x: (f.minX - a.minX) / a.width, y: (f.minY - a.minY) / a.height,
                                              w: f.width / a.width, h: f.height / a.height))
        }
    }

    public func plan(displays: DisplaySnapshot, windows: [WindowDescriptor]) -> PlacementPlan? {
        guard displays.signature == signature else { return nil }
        var remaining = windows.filter { !$0.state.isFullscreen }
        var placements: [WindowPlacement] = []
        var used = Set<WindowID>()
        // Reserve exact lifetime identities before matching reopened documents by title.
        enum Match { case identity, title, bundle }
        for match in [Match.identity, .title, .bundle] {
            for entry in entries where !used.contains(entry.window) {
                guard let display = displays.display(withUUID: entry.screen),
                      let index = remaining.firstIndex(where: { candidate in
                          if match == .identity { return candidate.id == entry.window && candidate.owner == entry.owner }
                          return candidate.owner.bundleID == entry.owner.bundleID &&
                              (match == .bundle || (entry.title?.isEmpty == false && entry.title == candidate.title))
                      }) else { continue }
                let window = remaining.remove(at: index)
                used.insert(entry.window)
                let a = display.workArea, r = entry.rect
                let f = CGRect(x: a.minX + a.width * r.x, y: a.minY + a.height * r.y,
                               width: a.width * r.w, height: a.height * r.h)
                guard !a.isEmpty, !f.isEmpty, f.isFiniteFrame else { continue }
                placements.append(WindowPlacement(windowID: window.id,
                    targetFrame: StashEdge.visible(f, in: a), targetDisplayID: display.id))
            }
        }
        return placements.isEmpty ? nil : PlacementPlan(generation: displays.generation, placements: placements)
    }
}

private extension CGRect {
    var isFiniteFrame: Bool { minX.isFinite && minY.isFinite && width.isFinite && height.isFinite }
}

import Cocoa
import VeloCore

@MainActor
final class SnapGroupController: NSObject {
    static let shared = SnapGroupController()
    private var registry = SnapGroups()
    private var pending = Set<WindowID>()
    private var divider = Set<WindowID>()
    private var monitor: Task<Void, Never>?
    private var revision = 0
    private let key = "Velo.DividerLayouts"
    private lazy var saved = (try? JSONDecoder().decode([DisplayProfile].self,
        from: UserDefaults.standard.data(forKey: key) ?? Data())) ?? []

    func group(for id: WindowID) -> SnapGroup? { registry.group(for: id) }

    private func currentGroup(_ id: WindowID?) async -> SnapGroup? {
        let snapshot = DisplayCache.shared.snapshot
        var target = id
        if target == nil {
            target = await AXExecutor.shared.run { AXExecutor.shared.focusedWindow(displays: snapshot)?.id }
        }
        await refresh()
        guard let target else { return nil }
        return registry.group(for: target)
    }

    func transferGroup(containing id: WindowID?, direction: Int) async {
        guard let group = await currentGroup(id) else { NSSound.beep(); return }
        let snapshot = DisplayCache.shared.snapshot
        guard let source = snapshot.display(withUUID: group.screen),
              let destination = snapshot.neighbor(from: source.id, offset: direction),
              let plan = group.planDisplayTransfer(from: source, to: destination,
                  gap: CGFloat(SettingsStore.shared.config.snapMargin), generation: snapshot.generation),
              await WindowEngine.shared.commit(plan: plan, byDivider: true, requireAll: true) else { NSSound.beep(); return }
    }

    func stashGroup(containing id: WindowID? = nil, edge: StashEdge) async {
        guard let group = await currentGroup(id),
              let screen = DisplayCache.shared.snapshot.display(withUUID: group.screen),
              await PowerController.shared.stashGroup(group.members, edge: edge, screen: screen, groupID: group.id)
        else { NSSound.beep(); return }
        revision &+= 1
        registry.dissolve(group.members[0].id)
    }

    func disable() {
        revision &+= 1
        monitor?.cancel()
        registry = SnapGroups()
        pending.removeAll()
        divider.removeAll()
    }

    func placed(_ ids: Set<WindowID>, byDivider: Bool) {
        guard SettingsStore.shared.config.power.snapGroups else { return }
        revision &+= 1
        pending.formUnion(ids)
        if byDivider { divider.formUnion(ids) }
        monitor?.cancel()
        monitor = Task {
            repeat {
                await refresh()
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            } while !registry.tracked.isEmpty || !pending.isEmpty
        }
    }

    func spaceChanged() async {
        revision &+= 1
        await refresh()
    }

    private func refresh() async {
        let version = revision
        let ids = pending.union(registry.tracked.keys)
        let displays = DisplayCache.shared.snapshot
        guard !ids.isEmpty else { return }
        let result = await AXExecutor.shared.run { () -> ([WindowDescriptor], Set<WindowID>)? in
            guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String: Any]] else { return nil }
            var onScreenIDs: [CGWindowID: [String: Any]] = [:]
            for row in rows where row[kCGWindowLayer as String] as? Int == 0 {
                if let number = row[kCGWindowNumber as String] as? CGWindowID { onScreenIDs[number] = row }
            }
            var offSpace = Set<WindowID>()
            let live = ids.compactMap { id -> WindowDescriptor? in
                let visible = onScreenIDs[id.cgWindowID]
                guard id.cgWindowID != 0, let app = NSRunningApplication(processIdentifier: id.pid),
                      let row = visible ?? (CGWindowListCopyWindowInfo(.optionIncludingWindow, id.cgWindowID)
                          as? [[String: Any]])?.first,
                      row[kCGWindowOwnerPID as String] as? pid_t == id.pid,
                      row[kCGWindowLayer as String] as? Int == 0,
                      let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds),
                      !WindowIndex.shared.isApproximateFullscreen(frame, on: displays.display(for: frame)) else { return nil }
                if visible == nil, !app.isHidden, !AXExecutor.shared.isMinimized(id) {
                    offSpace.insert(id)
                }
                return WindowDescriptor(id: id, owner: WindowIndex.shared.appInstance(for: app),
                                        cgID: id.cgWindowID, frame: frame)
            }
            return (live, offSpace)
        }
        guard let (live, offSpace) = result else { return }
        guard !Task.isCancelled, revision == version else { return }
        revision &+= 1
        let settings = SettingsStore.shared
        registry.reconcile(live: live.filter { !settings.isExcluded(bundleID: $0.owner.bundleID, in: .snapping) },
                           placed: pending, displays: displays, gap: CGFloat(settings.config.snapMargin), offSpace: offSpace)
        pending.removeAll()
        for group in registry.groups where group.members.contains(where: { divider.contains($0.id) }) {
            saved.removeAll { group.restore($0, on: displays) != nil }
            saved.insert(group.profile(on: displays), at: 0)
            saved = Array(saved.prefix(32))
            UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: key)
        }
        divider.removeAll()
    }

    func activate(_ id: WindowID) async {
        if registry.group(for: id) != nil || !pending.isEmpty {
            await refresh()
            if let group = registry.group(for: id) {
                await perform(group, selected: id, minimize: false)
                return
            }
        }
        await WindowEngine.shared.executeCommand(.focus(id))
    }

    private func perform(_ group: SnapGroup, selected id: WindowID, minimize: Bool) async {
        for command in group.commands(selected: id, minimize: minimize) {
            guard registry.group(for: id) == group else { return }
            if case .focus(let member) = command {
                NSRunningApplication(processIdentifier: member.pid)?.unhide()
            }
            await WindowEngine.shared.executeCommand(command)
        }
    }

    func badge(_ id: WindowID, separator: String = " · ") -> String {
        guard let group = registry.group(for: id) else { return "" }
        return L10n.format("group.badge", group.members.count) + separator
    }

    func attach(to view: NSView, id: WindowID) {
        view.toolTip = L10n.text("group.drag")
        guard let group = registry.group(for: id) else { return }
        let menu = NSMenu()
        var keys = ["group.raise", "group.minimize", "group.dissolve",
                    "shortcut.groupPreviousDisplay", "shortcut.groupNextDisplay"]
        if SettingsStore.shared.config.power.stash {
            keys += StashEdge.allCases.map { "group.stash." + $0.rawValue }
        }
        if saved.contains(where: { group.restore($0, on: DisplayCache.shared.snapshot) != nil }) {
            keys.append("group.restore")
        }
        for key in keys {
            let item = menu.addItem(withTitle: L10n.text(key), action: #selector(performGroup), keyEquivalent: "")
            item.target = self
            item.representedObject = (key, id, group)
        }
        view.menu = menu
        view.toolTip = L10n.text("group.hint") + "\n" + L10n.text("group.drag")
    }

    @objc private func performGroup(_ item: NSMenuItem) {
        guard let (action, id, expected) = item.representedObject as? (String, WindowID, SnapGroup) else { return }
        DockPreviewController.shared.hide()
        CommandTabPlusController.shared.dismiss()
        Task {
            await refresh()
            guard let group = registry.group(for: id), group == expected else { return }
            if let edge = StashEdge.allCases.first(where: { "group.stash." + $0.rawValue == action }) {
                await stashGroup(containing: id, edge: edge)
                return
            }
            switch action {
            case "shortcut.groupPreviousDisplay": await transferGroup(containing: id, direction: -1)
            case "shortcut.groupNextDisplay": await transferGroup(containing: id, direction: 1)
            case "group.dissolve":
                revision &+= 1
                registry.dissolve(id)
            case "group.restore":
                let displays = DisplayCache.shared.snapshot
                if let plan = saved.lazy.compactMap({ group.restore($0, on: displays) }).first {
                    await WindowEngine.shared.commit(plan: plan)
                }
            default:
                await perform(group, selected: id, minimize: action == "group.minimize")
            }
        }
    }
}

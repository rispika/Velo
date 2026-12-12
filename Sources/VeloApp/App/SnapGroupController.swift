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

    private func refresh() async {
        let version = revision
        let ids = pending.union(registry.tracked.keys)
        let displays = DisplayCache.shared.snapshot
        let live = await AXExecutor.shared.run {
            // Include minimized windows. Validate PID and CG identity before
            // using a frame, without polling every application's AX tree.
            ids.compactMap { id -> WindowDescriptor? in
                guard id.cgWindowID != 0, let app = NSRunningApplication(processIdentifier: id.pid),
                      let raw = CGWindowListCopyWindowInfo(.optionIncludingWindow, id.cgWindowID) as? [[String: Any]],
                      let row = raw.first, row[kCGWindowOwnerPID as String] as? pid_t == id.pid,
                      let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
                return WindowDescriptor(id: id, owner: WindowIndex.shared.appInstance(for: app),
                                        cgID: id.cgWindowID, frame: frame)
            }
        }
        guard !Task.isCancelled, revision == version else { return }
        revision &+= 1
        let settings = SettingsStore.shared
        registry.reconcile(live: live.filter { !settings.isExcluded(bundleID: $0.owner.bundleID, in: .snapping) },
                           placed: pending, displays: displays, gap: CGFloat(settings.config.snapMargin))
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

    func badge(_ id: WindowID) -> String {
        guard let group = registry.group(for: id) else { return "" }
        return L10n.format("group.badge", group.members.count) + " · "
    }

    func attach(to view: NSView, id: WindowID) {
        guard let group = registry.group(for: id) else { return }
        let menu = NSMenu()
        var keys = ["group.raise", "group.minimize", "group.dissolve"]
        if saved.contains(where: { group.restore($0, on: DisplayCache.shared.snapshot) != nil }) {
            keys.append("group.restore")
        }
        for key in keys {
            let item = menu.addItem(withTitle: L10n.text(key), action: #selector(performGroup), keyEquivalent: "")
            item.target = self
            item.representedObject = (key, id, group)
        }
        view.menu = menu
        view.toolTip = L10n.text("group.hint")
    }

    @objc private func performGroup(_ item: NSMenuItem) {
        guard let (action, id, expected) = item.representedObject as? (String, WindowID, SnapGroup) else { return }
        DockPreviewController.shared.hide()
        CommandTabPlusController.shared.dismiss()
        Task {
            await refresh()
            guard let group = registry.group(for: id), group == expected else { return }
            switch action {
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

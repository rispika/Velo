import AppKit
import VeloCore

/// Compact native macOS status bar item (`rectangle.split.2x2`) with a fully rebuilt
/// `NSMenu` on every open so toggles & shortcut labels always reflect `SettingsStore`.
@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    public static let shared = MenuBarController()

    private var statusItem: NSStatusItem?
    private var pendingActions: [MenuAction] = []

    private override init() { super.init() }

    public func setup() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "rectangle.split.2x2",
                accessibilityDescription: "Velo"
            )
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        setVisible(SettingsStore.shared.config.showMenuBarIcon)
    }

    func updateIcon() {
        let active = SafeModeController.shared.enabled
        statusItem?.button?.image = NSImage(systemSymbolName: active ? "shield.lefthalf.filled" : "rectangle.split.2x2",
                                            accessibilityDescription: active ? L10n.text("safe.enabled") : "Velo")
        statusItem?.button?.image?.isTemplate = true
    }

    public func setVisible(_ visible: Bool) {
        statusItem?.isVisible = visible
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        pendingActions.removeAll(keepingCapacity: true)
        let cfg = SettingsStore.shared.config

        add(to: menu, L10n.text("safe.title"), state: SafeModeController.shared.enabled) {
            SafeModeController.shared.set(.toggle)
        }
        let presets = NSMenu()
        for preset in PresentationPreset.allCases {
            add(to: presets, "\(preset.width) × \(preset.width * 9 / 16)") {
                Task { if !(await SafeModeController.shared.present(preset)) { NSSound.beep() } }
            }
        }
        menu.addItem(submenuItem(L10n.text("safe.present"), menu: presets))
        menu.addItem(.separator())

        // MARK: Quick Snaps
        let snapMenu = NSMenu()
        add(to: snapMenu, L10n.text("layout.leftHalf"))            { WindowEngine.shared.executeShortcut(.leftHalf) }
        add(to: snapMenu, L10n.text("layout.rightHalf"))            { WindowEngine.shared.executeShortcut(.rightHalf) }
        add(to: snapMenu, L10n.text("layout.topHalf"))            { WindowEngine.shared.executeShortcut(.topHalf) }
        add(to: snapMenu, L10n.text("layout.bottomHalf"))            { WindowEngine.shared.executeShortcut(.bottomHalf) }
        snapMenu.addItem(.separator())
        add(to: snapMenu, L10n.text("layout.maximize"))            { WindowEngine.shared.executeShortcut(.maximize) }
        add(to: snapMenu, L10n.text("layout.center"))              { WindowEngine.shared.executeShortcut(.center) }
        add(to: snapMenu, L10n.text("menu.restore"))              { WindowEngine.shared.executeShortcut(.restore) }
        snapMenu.addItem(.separator())
        add(to: snapMenu, L10n.text("shortcut.nextDisplay"))  { WindowEngine.shared.executeShortcut(.nextDisplay) }
        add(to: snapMenu, L10n.text("shortcut.previousDisplay"))  { WindowEngine.shared.executeShortcut(.previousDisplay) }
        for group in ShortcutActionID.extendedGroups {
            let submenu = NSMenu()
            for action in group.ids {
                add(to: submenu, action.displayName) { WindowEngine.shared.executeShortcut(action) }
            }
            snapMenu.addItem(submenuItem(L10n.text(group.titleKey), menu: submenu))
        }
        menu.addItem(submenuItem(L10n.text("menu.quickSnap"), menu: snapMenu))

        // MARK: Smart Tiling
        let tileMenu = NSMenu()
        add(to: tileMenu, L10n.text("menu.tileTwo"))  { WindowEngine.shared.executeShortcut(.autoTileTwo) }
        add(to: tileMenu, L10n.text("menu.tileThree"))  { WindowEngine.shared.executeShortcut(.autoTileThree) }
        add(to: tileMenu, L10n.text("menu.tileQuad")) { WindowEngine.shared.executeShortcut(.autoTileQuad) }
        add(to: tileMenu, ShortcutActionID.autoTileMaster.displayName) { WindowEngine.shared.executeShortcut(.autoTileMaster) }
        for action in [ShortcutActionID.tileWide, .tileLeft70, .tileRight70] {
            add(to: tileMenu, action.displayName) { WindowEngine.shared.executeShortcut(action) }
        }
        menu.addItem(submenuItem(L10n.text("menu.smartTile"), menu: tileMenu))

        let controller = WorkspaceController.shared
        if controller.profiles.isEmpty {
            add(to: menu, L10n.text("workspace.manage")) { SettingsWindowController.shared.showWorkspaces() }
        } else {
            let workspaces = NSMenu()
            for workspace in controller.profiles {
                add(to: workspaces, workspace.name, state: controller.active == workspace.name) {
                    controller.activate(workspace.name)
                }
            }
            menu.addItem(submenuItem(L10n.text("workspace.title"), menu: workspaces))
        }

        let profiles = NSMenu()
        add(to: profiles, L10n.text("power.save")) { Task { await PowerController.shared.save(name: "") } }
        for profile in PowerController.shared.profiles where profile.signature == DisplayCache.shared.snapshot.signature {
            add(to: profiles, profile.name) { Task { await PowerController.shared.restore(profile) } }
        }
        menu.addItem(submenuItem(L10n.text("power.profiles"), menu: profiles))
        if cfg.power.stash {
            let stash = NSMenu()
            for action in [ShortcutActionID.stashLeft, .stashRight, .stashBottom, .peek] {
                add(to: stash, action.displayName) { WindowEngine.shared.executeShortcut(action) }
            }
            if cfg.power.snapGroups {
                stash.addItem(.separator())
                for edge in StashEdge.allCases {
                    add(to: stash, L10n.text("group.stash." + edge.rawValue)) {
                        Task { await SnapGroupController.shared.stashGroup(edge: edge) }
                    }
                }
            }
            menu.addItem(submenuItem(L10n.text("power.stash"), menu: stash))
        }

        // MARK: Quick Actions
        add(to: menu, L10n.text("shortcut.hideAllWindows")) { WindowEngine.shared.executeShortcut(.hideAllWindows) }
        add(to: menu, L10n.text("shortcut.hideOtherWindows"))     { WindowEngine.shared.executeShortcut(.hideOtherWindows) }

        menu.addItem(.separator())

        // MARK: Feature Toggles
        addToggle(to: menu, L10n.text("snapping.edge"),   keyPath: \.edgeSnapEnabled, config: cfg)
        addToggle(to: menu, L10n.text("snapping.island"), keyPath: \.snapIslandEnabled, config: cfg)
        addToggle(to: menu, "TrackFlow",  keyPath: \.trackFlowEnabled, config: cfg)
        addToggle(to: menu, L10n.text("dock.preview"),  keyPath: \.dockPreviewEnabled, config: cfg)
        addToggle(to: menu, "Cmd-Tab Plus", keyPath: \.commandTabPlusEnabled, config: cfg)

        menu.addItem(.separator())

        add(to: menu, L10n.text("menu.settings"), key: ",") { SettingsWindowController.shared.show() }
        add(to: menu, L10n.text("menu.onboarding")) { OnboardingWindowController.shared.show() }

        menu.addItem(.separator())
        add(to: menu, L10n.text("menu.quit"), key: "q") { NSApplication.shared.terminate(nil) }
    }

    private func submenuItem(_ title: String, menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func add(
        to menu: NSMenu,
        _ title: String,
        key: String = "",
        state: Bool? = nil,
        action: @escaping @MainActor () -> Void
    ) {
        let target = MenuAction(action)
        pendingActions.append(target)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.invoke), keyEquivalent: key)
        item.target = target
        if let state {
            item.state = state ? .on : .off
        }
        menu.addItem(item)
    }

    private func addToggle(
        to menu: NSMenu,
        _ title: String,
        keyPath: WritableKeyPath<VeloConfiguration, Bool>,
        config: VeloConfiguration
    ) {
        add(to: menu, title, state: config[keyPath: keyPath]) {
            SettingsStore.shared.update { $0[keyPath: keyPath].toggle() }
        }
    }
}

/// Closure-backed `NSMenuItem` target (AppKit targets are weak, so instances are
/// retained in `MenuBarController.pendingActions` until the next menu rebuild).
@MainActor
private final class MenuAction: NSObject {
    private let block: @MainActor () -> Void

    init(_ block: @escaping @MainActor () -> Void) {
        self.block = block
    }

    @objc func invoke() {
        block()
    }
}

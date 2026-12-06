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

        // MARK: Quick Snaps
        let snapMenu = NSMenu()
        add(to: snapMenu, "左半屏")            { WindowEngine.shared.executeShortcut(.leftHalf) }
        add(to: snapMenu, "右半屏")            { WindowEngine.shared.executeShortcut(.rightHalf) }
        add(to: snapMenu, "上半屏")            { WindowEngine.shared.executeShortcut(.topHalf) }
        add(to: snapMenu, "下半屏")            { WindowEngine.shared.executeShortcut(.bottomHalf) }
        snapMenu.addItem(.separator())
        add(to: snapMenu, "最大化")            { WindowEngine.shared.executeShortcut(.maximize) }
        add(to: snapMenu, "居中")              { WindowEngine.shared.executeShortcut(.center) }
        add(to: snapMenu, "还原")              { WindowEngine.shared.executeShortcut(.restore) }
        snapMenu.addItem(.separator())
        add(to: snapMenu, "移动到下个显示器")  { WindowEngine.shared.executeShortcut(.nextDisplay) }
        add(to: snapMenu, "移动到上个显示器")  { WindowEngine.shared.executeShortcut(.previousDisplay) }
        menu.addItem(submenuItem("快速分屏", menu: snapMenu))

        // MARK: Smart Tiling
        let tileMenu = NSMenu()
        add(to: tileMenu, "双列平铺")  { WindowEngine.shared.executeShortcut(.autoTileTwo) }
        add(to: tileMenu, "三列平铺")  { WindowEngine.shared.executeShortcut(.autoTileThree) }
        add(to: tileMenu, "四宫格平铺") { WindowEngine.shared.executeShortcut(.autoTileQuad) }
        menu.addItem(submenuItem("智能多窗平铺", menu: tileMenu))

        // MARK: Quick Actions
        add(to: menu, "隐藏/恢复所有窗口") { WindowEngine.shared.executeShortcut(.hideAllWindows) }
        add(to: menu, "隐藏其他窗口")     { WindowEngine.shared.executeShortcut(.hideOtherWindows) }

        menu.addItem(.separator())

        // MARK: Feature Toggles
        addToggle(to: menu, "边缘分屏",   keyPath: \.edgeSnapEnabled, config: cfg)
        addToggle(to: menu, "悬浮分屏岛", keyPath: \.snapIslandEnabled, config: cfg)
        addToggle(to: menu, "TrackFlow",  keyPath: \.trackFlowEnabled, config: cfg)
        addToggle(to: menu, "Dock 预览",  keyPath: \.dockPreviewEnabled, config: cfg)
        addToggle(to: menu, "Cmd-Tab Plus", keyPath: \.commandTabPlusEnabled, config: cfg)

        menu.addItem(.separator())

        add(to: menu, "打开设置…", key: ",") { SettingsWindowController.shared.show() }
        add(to: menu, "权限与引导…") { OnboardingWindowController.shared.show() }

        menu.addItem(.separator())
        add(to: menu, "退出 Velo", key: "q") { NSApplication.shared.terminate(nil) }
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

import Cocoa
import VeloCore

/// Dock Lock enablement gate + native prerequisite HUD.
@MainActor
public final class DockLockController {
    public static let shared = DockLockController()

    private var hud: DockLockPrerequisitePanel?
    private var hudLanguage: VeloLanguage?

    private init() {}

    public func currentPrerequisites() -> DockLockPrerequisites {
        DisplayCache.shared.readDockLockPrerequisites()
    }

    /// Returns `true` only when all Dock Lock prerequisites are satisfied and settings were persisted.
    @discardableResult
    public func attemptEnable(displayUUID: String?) -> Bool {
        let prerequisites = currentPrerequisites()
        if prerequisites.isSatisfied {
            hideHUD()
            let resolvedUUID = displayUUID ?? DisplayCache.shared.snapshot.primary?.uuid
            SettingsStore.shared.update { config in
                config.dockLockEnabled = true
                config.dockLockDisplayUUID = resolvedUUID
            }
            return true
        }

        ensureHUD().present(prerequisites: prerequisites)
        return false
    }

    public func hideHUD() {
        hud?.hidePanel()
    }

    private func ensureHUD() -> DockLockPrerequisitePanel {
        let language = L10n.language
        if let hud, hudLanguage == language { return hud }
        hud?.hidePanel()
        let panel = DockLockPrerequisitePanel()
        hud = panel
        hudLanguage = language
        return panel
    }
}

// MARK: - Private prerequisite HUD

@MainActor
private final class DockLockPrerequisitePanel: NSPanel {
    private struct ChecklistItem {
        let title: String
        let keyPath: KeyPath<DockLockPrerequisites, Bool>
    }

    private let items: [ChecklistItem] = [
        ChecklistItem(title: L10n.text("dock.lock.atScreenBottom"), keyPath: \.dockAtBottom),
        ChecklistItem(title: L10n.text("dock.lock.disableAutoHide"), keyPath: \.autoHideDisabled),
        ChecklistItem(title: L10n.text("dock.lock.enableSpaces"), keyPath: \.separateSpacesEnabled),
    ]

    private var iconViews: [NSImageView] = []
    private var timer: Timer?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 224),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        acceptsMouseMovedEvents = true

        let content = DockLockHUDContentView(frame: NSRect(x: 0, y: 0, width: 380, height: 224))
        content.autoresizingMask = [.width, .height]
        contentView = content
        configureContent(content)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(prerequisites: DockLockPrerequisites) {
        refresh(with: prerequisites)
        positionOnPrimaryDisplay()
        orderFrontRegardless()
        startLiveRefresh()
    }

    func hidePanel() {
        timer?.invalidate()
        timer = nil
        orderOut(nil)
    }

    private func startLiveRefresh() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh(with: DisplayCache.shared.readDockLockPrerequisites())
            }
        }
    }

    private func refresh(with prerequisites: DockLockPrerequisites) {
        for (index, item) in items.enumerated() {
            let satisfied = prerequisites[keyPath: item.keyPath]
            let symbol = satisfied ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            let tint: NSColor = satisfied ? .systemGreen : .systemOrange
            iconViews[index].image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.title)
            iconViews[index].contentTintColor = tint
        }
    }

    private func configureContent(_ content: DockLockHUDContentView) {
        content.material = .hudWindow
        content.blendingMode = .behindWindow
        content.state = .active
        content.wantsLayer = true
        content.layer?.cornerRadius = 18
        content.layer?.masksToBounds = true
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        let title = NSTextField(labelWithString: L10n.text("dock.lock.requirements"))
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .white
        title.alignment = .center
        title.frame = NSRect(x: 20, y: 18, width: 340, height: 22)
        content.addSubview(title)

        for (index, item) in items.enumerated() {
            let rowY = CGFloat(52 + index * 40)
            let icon = NSImageView(frame: NSRect(x: 28, y: rowY, width: 20, height: 20))
            icon.imageScaling = .scaleProportionallyDown
            icon.contentTintColor = .systemOrange
            content.addSubview(icon)
            iconViews.append(icon)

            let label = NSTextField(labelWithString: item.title)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .white
            label.frame = NSRect(x: 58, y: rowY + 2, width: 284, height: 18)
            content.addSubview(label)
        }

        let button = NSButton(title: L10n.text("permissions.openSettings"), target: self, action: #selector(openSystemSettings))
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.font = .systemFont(ofSize: 12, weight: .semibold)
        button.frame = NSRect(x: 120, y: 178, width: 140, height: 28)
        content.addSubview(button)
    }

    private func positionOnPrimaryDisplay() {
        let size = frame.size
        var visible = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let snapshot = DisplayCache.shared.snapshot
        if let primary = snapshot.primary {
            visible = ScreenGeometry.quartzToAppKit(
                primary.visibleFrame,
                appKitFlipY: snapshot.appKitFlipY
            )
        }
        let x = visible.midX - size.width * 0.5
        let y = visible.maxY - size.height - 18
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
    }

    @objc private func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}

@MainActor
private final class DockLockHUDContentView: NSVisualEffectView {
    override var isFlipped: Bool { true }
}

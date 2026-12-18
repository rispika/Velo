import Cocoa
import CoreAudio
import VeloCore

@MainActor
final class SafeModeController: ObservableObject {
    static let shared = SafeModeController()
    @Published private(set) var enabled = false
    private(set) var policy = SafeModePolicy()
    private var detector = MeetingDetectorPolicy()
    private var manual: Bool?
    private var polling: Task<Void, Never>?
    private var transition: Task<Void, Never>?
    private var hudTask: Task<Void, Never>?
    private lazy var hud = OverlayPanelFactory.makeBorderlessPanel(level: .popUpMenu)

    var deferPrivate: Bool { enabled && SettingsStore.shared.config.safeModeSkipPrivacyInSwitcher }
    func protects(_ window: WindowDescriptor) -> Bool {
        enabled && (policy.matches(window) || PowerController.shared.isProtected(window.id))
    }

    func privateApp(_ app: NSRunningApplication) -> Bool {
        enabled && (policy.matches(app.bundleIdentifier ?? "") ||
                    PowerController.shared.hasProtectedWindow(pid: app.processIdentifier))
    }

    func configure() {
        let config = SettingsStore.shared.config
        let next = SafeModePolicy(bundleIDs: config.safeModePrivacyBundleIDs,
                                  titleKeywords: config.safeModePrivacyTitleKeywords)
        if next != policy {
            policy = next
            if enabled { apply(true) }
        }
        guard config.safeModeAutoDetect else {
            polling?.cancel()
            polling = nil
            detector = MeetingDetectorPolicy()
            // Leave a currently active protection session intact when importing settings.
            manual = enabled ? true : nil
            return
        }
        guard polling == nil else { return }
        polling = Task {
            while !Task.isCancelled {
                let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                let mic = await Task.detached(priority: .utility) { Self.inputRunning() }.value
                guard !Task.isCancelled else { return }
                let active = detector.update(running: running, microphone: mic,
                    now: ProcessInfo.processInfo.systemUptime, manual: manual)
                if manual == false && !mic && !detector.automatic { manual = nil }
                if active != enabled { apply(active) }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private nonisolated static func inputRunning() -> Bool {
        func read(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<UInt32>.size)
            var value: UInt32 = 0
            return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : 0
        }
        let device = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        return device != 0 && read(device, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0
    }

    func set(_ action: SafeModeAction) {
        let next = action == .toggle ? !enabled : action == .on
        manual = next ? true : (polling == nil ? nil : false)
        if next != enabled || action == .on { apply(next) }
    }

    private func apply(_ active: Bool) {
        enabled = active
        PreviewDrag.shared.cancel()
        CommandTabPlusController.shared.dismiss()
        DockPreviewController.shared.hide()
        ThumbnailCache.shared.purgeAll()
        MenuBarController.shared.updateIcon()
        AppCoordinator.shared.publishTapPolicy()
        hudTask?.cancel()
        hud.orderOut(nil)
        if active { showHUD() }
        let previous = transition
        previous?.cancel()
        transition = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            if active { await PowerController.shared.protect(policy) }
            else { await PowerController.shared.restoreProtected() }
        }
    }

    private func showHUD() {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let label = NSTextField(labelWithString: L10n.text("safe.enabled"))
        label.textColor = .white
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: 18, y: 10))
        let frame = NSRect(x: area.midX - label.frame.midX, y: area.maxY - 64,
                           width: label.frame.width + 36, height: label.frame.height + 20)
        hud.setFrame(frame, display: false)
        hud.contentView?.wantsLayer = true
        hud.contentView?.layer?.cornerRadius = 12
        hud.contentView?.layer?.backgroundColor = NSColor.systemGreen.blended(withFraction: 0.45, of: .black)?.cgColor
        hud.contentView?.subviews = [label]
        hud.orderFrontRegardless()
        hudTask = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            hud.orderOut(nil)
        }
    }

    func present(_ preset: PresentationPreset) async -> Bool {
        let snapshot = DisplayCache.shared.snapshot
        guard let window = await AXExecutor.shared.run({ AXExecutor.shared.focusedWindow(displays: snapshot) }),
              !window.state.isFullscreen, !protects(window), let frame = window.frame,
              let display = snapshot.display(for: frame), !display.workArea.isEmpty,
              !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID, in: .snapping) else { return false }
        return await WindowEngine.shared.commit(plan: PlacementPlan(generation: snapshot.generation, placements: [
            WindowPlacement(windowID: window.id, targetFrame: preset.frame(in: display.workArea),
                            targetDisplayID: display.id, recordHistory: true)
        ]))
    }

    // Blur an app icon only. The original window pixels never enter this view.
    func mask(_ view: NSImageView, pid: pid_t) {
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.cornerRadius = 8
        view.layer?.backgroundColor = NSColor.darkGray.withAlphaComponent(0.6).cgColor
        let blur = NSImageView(frame: view.bounds)
        blur.autoresizingMask = [.width, .height]
        blur.image = ThumbnailCache.shared.appIcon(for: pid)
        blur.imageScaling = .scaleProportionallyUpOrDown
        blur.alphaValue = 0.45
        blur.wantsLayer = true
        if let filter = CIFilter(name: "CIGaussianBlur") {
            filter.setValue(14, forKey: kCIInputRadiusKey)
            blur.contentFilters = [filter]
        }
        view.addSubview(blur)
        let lock = NSImageView(frame: view.bounds)
        lock.autoresizingMask = [.width, .height]
        lock.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: L10n.text("safe.title"))
        lock.symbolConfiguration = .init(pointSize: 28, weight: .medium)
        lock.contentTintColor = .white
        view.addSubview(lock)
    }
}

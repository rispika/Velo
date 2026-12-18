import Cocoa
import VeloCore

@MainActor
final class QuickRing {
    static let shared = QuickRing()
    private lazy var panel = OverlayPanelFactory.makeBorderlessPanel(level: .popUpMenu)
    private var center: CGPoint?
    private var origin: CGPoint?
    private var lookup: Task<Void, Never>?
    private var target: WindowDescriptor?
    private let caption = NSTextField(labelWithString: "")
    private var timeout: Task<Void, Never>?
    private var labels: [NSTextField] = []
    private var selection: RingSector?

    func handle(_ intent: TapIntent) {
        switch intent {
        case .ringBegin(let point, _):
            finish(nil)
            let snapshot = DisplayCache.shared.snapshot
            guard let display = snapshot.display(containing: point) else { NSSound.beep(); return }
            let excluded = SettingsStore.shared.excludedBundleIDSet(for: .snapping)
            lookup = Task {
                let window = await AXExecutor.shared.run { () -> WindowDescriptor? in
                    let windows = WindowIndex.shared.visibleWindows(displays: snapshot)
                    guard let hit = RingSector.target(at: point, windows: windows, excluded: excluded),
                          let element = AXExecutor.shared.resolveElement(for: hit.id).element,
                          let live = AXExecutor.shared.describe(window: element, owner: hit.owner,
                                                               displays: snapshot, isFocused: hit.state.isFocused),
                          !live.state.isFullscreen, !live.state.isMinimized,
                          live.frame?.contains(point) == true else { return nil }
                    return live
                }
                guard !Task.isCancelled else { return }
                guard let window else { NSSound.beep(); return }
                target = window
                origin = point
                let anchor = RingSector.center(at: point, in: display.workArea)
                center = anchor
                let p = ScreenGeometry.quartzToAppKit(anchor, appKitFlipY: snapshot.appKitFlipY)
                panel.setFrame(CGRect(x: p.x - 110, y: p.y - 110, width: 220, height: 220), display: false)
                if labels.isEmpty { build() }
                caption.stringValue = L10n.text("ring.cancel")
                panel.orderFrontRegardless()
            }
            timeout = Task {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                finish(nil)
            }
        case .ringEnd(let point, _): finish(point)
        case .tapDisabledReset: finish(nil)
        default: break
        }
    }

    private func build() {
        let deadZone = NSView(frame: CGRect(x: 88, y: 88, width: 44, height: 44))
        deadZone.wantsLayer = true
        deadZone.layer?.cornerRadius = 22
        deadZone.layer?.borderWidth = 2
        deadZone.layer?.borderColor = NSColor.white.cgColor
        deadZone.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        panel.contentView?.addSubview(deadZone)
        caption.frame = CGRect(x: 56, y: 98, width: 108, height: 24)
        caption.font = .systemFont(ofSize: 12, weight: .semibold)
        caption.alignment = .center
        caption.textColor = .white
        caption.wantsLayer = true
        caption.layer?.cornerRadius = 8
        caption.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.9).cgColor
        panel.contentView?.addSubview(caption)
        let symbols = ["→", "⅓ →", "↓", "← ⅓", "←", "⤢", "↑", "▣ →"]
        for sector in RingSector.allCases {
            let angle = CGFloat(sector.rawValue) * .pi / 4
            let label = NSTextField(labelWithString: symbols[sector.rawValue])
            label.font = .systemFont(ofSize: 17, weight: .semibold)
            label.alignment = .center
            label.textColor = .white
            label.frame = CGRect(x: 84 + 79 * cos(angle), y: 94 - 79 * sin(angle), width: 52, height: 32)
            label.wantsLayer = true
            label.layer?.cornerRadius = 10
            label.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
            panel.contentView?.addSubview(label)
            labels.append(label)
        }
    }

    func move(_ point: CGPoint) {
        guard let center else { return }
        highlight(point == origin ? nil : RingSector.select(from: center, to: point))
    }

    private func highlight(_ next: RingSector?) {
        guard next != selection else { return }
        if let next {
            if next == .nextDisplay, let target, SnapGroupController.shared.group(for: target.id) != nil {
                caption.stringValue = L10n.text("group.ring")
            } else if case .layout(let id, _) = next.action { caption.stringValue = L10n.text("layout." + id.rawValue) }
            else { caption.stringValue = L10n.text("hud.nextDisplay") }
        } else { caption.stringValue = L10n.text("ring.cancel") }
        selection = next
        for (index, label) in labels.enumerated() {
            let active = next?.rawValue == index
            label.layer?.backgroundColor = (active ? NSColor.white : NSColor.black.withAlphaComponent(0.82)).cgColor
            label.textColor = active ? .black : .white
        }
    }

    private func finish(_ point: CGPoint?) {
        lookup?.cancel()
        timeout?.cancel()
        guard let center, let target else { return }
        panel.orderOut(nil)
        highlight(nil)
        self.center = nil
        self.target = nil
        guard let point, point != origin, let sector = RingSector.select(from: center, to: point) else { return }
        Task {
            if sector == .nextDisplay, SnapGroupController.shared.group(for: target.id) != nil {
                let direction = NSEvent.modifierFlags.contains(.shift) ? -1 : 1
                await SnapGroupController.shared.transferGroup(containing: target.id, direction: direction)
            } else {
                await WindowEngine.shared.execute(action: sector.action, on: target)
            }
        }
    }
}

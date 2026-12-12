import Cocoa
import VeloCore

@MainActor
final class QuickRing {
    static let shared = QuickRing()
    private lazy var panel = OverlayPanelFactory.makeBorderlessPanel(level: .popUpMenu)
    private var center: CGPoint?
    private var target: Task<WindowDescriptor?, Never>?
    private var timeout: Task<Void, Never>?
    private var labels: [NSTextField] = []
    private var selection: RingSector?

    func handle(_ intent: TapIntent) {
        switch intent {
        case .ringBegin(let point, _):
            finish(nil)
            let snapshot = DisplayCache.shared.snapshot
            center = point
            target = Task {
                await AXExecutor.shared.run {
                    RingSector.target(at: point, windows: WindowIndex.shared.visibleWindows(displays: snapshot))
                }
            }
            let p = ScreenGeometry.quartzToAppKit(point, appKitFlipY: snapshot.appKitFlipY)
            panel.setFrame(CGRect(x: p.x - 110, y: p.y - 110, width: 220, height: 220), display: false)
            if labels.isEmpty { build() }
            panel.orderFrontRegardless()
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
        highlight(RingSector.select(from: center, to: point))
    }

    private func highlight(_ next: RingSector?) {
        guard next != selection else { return }
        selection = next
        for (index, label) in labels.enumerated() {
            let active = next?.rawValue == index
            label.layer?.backgroundColor = (active ? NSColor.white : NSColor.black.withAlphaComponent(0.82)).cgColor
            label.textColor = active ? .black : .white
        }
    }

    private func finish(_ point: CGPoint?) {
        guard let center, let target else { return }
        timeout?.cancel()
        panel.orderOut(nil)
        highlight(nil)
        self.center = nil
        self.target = nil
        guard let point, let sector = RingSector.select(from: center, to: point) else { target.cancel(); return }
        Task {
            guard let window = await target.value else { return }
            await WindowEngine.shared.execute(action: sector.action, on: window)
        }
    }
}

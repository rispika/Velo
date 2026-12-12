import Cocoa
import VeloCore

@MainActor
final class PowerController: ObservableObject {
    static let shared = PowerController()
    private static let profilesKey = "Velo.DisplayProfiles"
    @Published private(set) var profiles: [DisplayProfile] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(profiles) {
                UserDefaults.standard.set(data, forKey: Self.profilesKey)
            }
        }
    }

    private var displays: DisplaySnapshot { DisplayCache.shared.snapshot }
    private var debounce: Task<Void, Never>?
    private var currentDrag: DragSession?
    private var stashed: [StashRecord] = []
    private var lastPeek: StashRecord?
    private var stashEpoch = 0
    private let stashQueue = DispatchQueue(label: "com.velo.stash", qos: .userInteractive)

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.profilesKey),
           let saved = try? JSONDecoder().decode([DisplayProfile].self, from: data) {
            profiles = saved
        }
    }

    func run(_ route: VeloRoute) async {
        switch route {
        case .workspace(let name): WorkspaceController.shared.activate(name)
        case .layout(let layout): await WindowEngine.shared.execute(action: .layout(layout, allowCycle: false))
        case .tile(let preset): await WindowEngine.shared.autoTile(preset)
        case .save: await save(name: "")
        case .restore: await restore()
        case .stash(let edge): await stash(edge)
        case .peek:
            guard SettingsStore.shared.config.power.stash else { return }
            if let entry = stashed.last { reveal(entry) }
            else if let lastPeek { await stash(lastPeek.edge, target: lastPeek.id) }
        }
    }

    private func candidates(in snapshot: DisplaySnapshot) async -> [WindowDescriptor] {
        let excluded = SettingsStore.shared.excludedBundleIDSet(for: .snapping)
        let hidden = Set(stashed.map(\.id))
        return await AXExecutor.shared.run {
            let visible = WindowIndex.shared.visibleWindows(displays: snapshot).filter {
                !hidden.contains($0.id) && !excluded.contains($0.owner.bundleID) && !$0.state.isFullscreen
            }
            // CG omits window names without Screen Recording permission. Read AX
            // titles for those apps so documents can match across relaunches.
            var details: [WindowID: WindowDescriptor] = [:]
            for pid in Set(visible.filter { $0.title?.isEmpty != false }.map(\.owner.pid)) {
                guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
                for window in AXExecutor.shared.windows(for: app, displays: snapshot) {
                    details[window.id] = window
                }
            }
            return visible.map { details[$0.id] ?? $0 }
        }
    }

    func save(name: String) async {
        let snap = displays
        let windows = await candidates(in: snap)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = DisplayProfile(name: trimmed.isEmpty ? Date.now.formatted() : trimmed,
                                     displays: snap, windows: windows)
        guard !profile.entries.isEmpty, displays.signature == snap.signature else { NSSound.beep(); return }
        profiles.insert(profile, at: 0)
    }

    func delete(_ profile: DisplayProfile) {
        profiles.removeAll { $0.id == profile.id }
    }

    func restore(_ selected: DisplayProfile? = nil, automatic: Bool = false) async {
        let snap = displays
        guard let profile = selected ?? profiles.first(where: { $0.signature == snap.signature }) else { return }
        let windows = await candidates(in: snap)
        guard !Task.isCancelled, snap.signature == displays.signature,
              !automatic || SettingsStore.shared.config.power.autoRestore,
              let plan = profile.plan(displays: displays, windows: windows) else { return }
        await WindowEngine.shared.commit(plan: plan)
    }

    func screenChanged() {
        debounce?.cancel()
        _ = DisplayCache.shared.refresh()
        restoreAll()
        debounce = Task {
            do { try await Task.sleep(for: .milliseconds(1300)) } catch { return }
            if !stashed.isEmpty { restoreAll() }
            if SettingsStore.shared.config.power.autoRestore { await restore(automatic: true) }
        }
    }

    // Keep only the latest pointer while an AX write is pending. A quick mouse-up
    // can arrive even before hit-testing finishes, so retain the final sample.
    private final class DragSession {
        let timestamp: TimeInterval
        let points = AsyncStream<CGPoint>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var worker: Task<Void, Never>?
        init(_ timestamp: TimeInterval) { self.timestamp = timestamp }
    }

    func handle(_ intent: TapIntent) {
        switch intent {
        case .modifierBegin(let gesture, let timestamp, _):
            let session = DragSession(timestamp)
            currentDrag?.worker?.cancel()
            currentDrag = session
            let snapshot = displays
            session.worker = Task {
                guard let window = await AXExecutor.shared.run({
                    WindowIndex.shared.windowAt(point: gesture.start, displays: snapshot)
                }), let frame = window.frame, !window.state.isFullscreen,
                    SettingsStore.shared.config.power.background || window.state.isFocused,
                    !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID, in: .snapping)
                else { return }
                var recorded = false
                for await point in session.points.stream {
                    guard !Task.isCancelled else { break }
                    let target = gesture.frame(from: frame, to: point)
                    let plan = placement(window.id, target)
                    if let applied = await AXExecutor.shared.applyAsync(plan: plan).first,
                       !recorded, applied.2 != frame {
                        WindowEngine.shared.recordDrag(window.id, from: frame, to: applied.2)
                        recorded = true
                    }
                }
            }
        case .modifierEnd(let point, _):
            currentDrag?.points.continuation.yield(point)
            currentDrag?.points.continuation.finish()
            currentDrag = nil
        case .tapDisabledReset:
            currentDrag?.worker?.cancel()
            currentDrag = nil
        case .mouseDown(let point, _, _, _):
            if let entry = stashed.last(where: { $0.strip.contains(point) }) { reveal(entry) }
        default: break
        }
    }

    func drag(to point: CGPoint, start: TimeInterval) {
        guard currentDrag?.timestamp == start else { return }
        currentDrag?.points.continuation.yield(point)
    }

    private func placement(_ id: WindowID, _ frame: CGRect) -> PlacementPlan {
        PlacementPlan(generation: displays.generation, placements: [
            WindowPlacement(windowID: id, targetFrame: frame,
                            targetDisplayID: displays.display(for: frame)?.id ?? displays.primaryID, recordHistory: false)
        ])
    }

    private struct StashRecord {
        let id: WindowID
        let original: CGRect
        let screen: String
        let edge: StashEdge
        let strip: CGRect
    }

    private func stash(_ edge: StashEdge, target: WindowID? = nil) async {
        let snapshot = displays, epoch = stashEpoch
        guard SettingsStore.shared.config.power.stash else { return }
        let window = await AXExecutor.shared.run {
            if let target { return WindowIndex.shared.visibleWindows(displays: snapshot).first { $0.id == target } }
            return AXExecutor.shared.focusedWindow(displays: snapshot)
        }
        guard epoch == stashEpoch, SettingsStore.shared.config.power.stash,
              let window, let frame = window.frame, !window.state.isFullscreen,
              !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID, in: .snapping),
              let display = snapshot.display(for: frame) else { return }
        if let previous = stashed.first(where: { $0.id == window.id }) { reveal(previous); return }
        let tucked = edge.tucked(frame, in: display.workArea)
        // Never park a window across the seam onto a neighboring screen.
        guard !snapshot.displays.contains(where: { $0.id != display.id && $0.bounds.intersects(tucked) })
        else { NSSound.beep(); return }
        let entry = StashRecord(id: window.id, original: frame, screen: display.uuid,
                                edge: edge, strip: tucked.intersection(display.workArea))
        stashed.append(entry)
        let plan = placement(entry.id, tucked)
        stashQueue.async {
            let actual = AXExecutor.shared.apply(plan: plan).first?.2
            if actual?.intersects(entry.strip) != true {
                Task { @MainActor in
                    if self.stashEpoch == epoch && self.stashed.contains(where: { $0.id == entry.id }) {
                        self.reveal(entry)
                    }
                }
            }
        }
    }

    private func reveal(_ entry: StashRecord) {
        guard let target = StashEdge.recovery(original: entry.original, screen: entry.screen, displays: displays),
              let screen = displays.display(for: target) else { return }
        let plan = placement(entry.id, target)
        // A serial barrier prevents a queued tuck from overtaking shutdown recovery.
        let recovered = stashQueue.sync {
            for _ in 0..<2 {
                if let actual = AXExecutor.shared.apply(plan: plan).first?.2,
                   screen.workArea.contains(CGPoint(x: actual.midX, y: actual.midY)) { return true }
                if AXExecutor.shared.checkWindowExistence(entry.id) == .missing { return true }
            }
            return false
        }
        if recovered {
            stashed.removeAll { $0.id == entry.id }
            lastPeek = entry
        }
    }

    func restoreAll() {
        stashEpoch &+= 1
        for entry in stashed { reveal(entry) }
        lastPeek = nil
    }
}

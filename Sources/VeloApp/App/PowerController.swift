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
    private var lastSignature: [String] = DisplayCache.shared.snapshot.signature
    private var pendingWake = false
    private var debounce: Task<Void, Never>?
    private var currentDrag: DragSession?
    private static let stashKey = "Velo.StashedWindows"
    private var stashed: [StashRecord] = [] {
        didSet {
            if stashed.isEmpty { UserDefaults.standard.removeObject(forKey: Self.stashKey) }
            else if let data = try? JSONEncoder().encode(stashed) {
                UserDefaults.standard.set(data, forKey: Self.stashKey)
            }
        }
    }
    private var lastPeek: StashRecord?
    private var stashEpoch = 0
    private let stashQueue = DispatchQueue(label: "com.velo.stash", qos: .userInteractive)

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.stashKey),
           let saved = try? JSONDecoder().decode([StashRecord].self, from: data) {
            stashed = saved
        }
        if let data = UserDefaults.standard.data(forKey: Self.profilesKey),
           let saved = try? JSONDecoder().decode([DisplayProfile].self, from: data) {
            profiles = saved
        }
    }

    @discardableResult
    func run(_ route: VeloRoute) async -> Bool {
        switch route {
        case .workspace(let name):
            guard WorkspaceController.shared.profiles.contains(where: { $0.name == name }) else { return false }
            WorkspaceController.shared.activate(name)
            return true
        case .layout(let layout): return await WindowEngine.shared.execute(action: .layout(layout, allowCycle: false))
        case .tile(let preset): return await WindowEngine.shared.autoTile(preset)
        case .save: return await save(name: "", reportFailure: false)
        case .restore: return await restore()
        case .stash(let edge): return await stash(edge)
        case .peek:
            guard SettingsStore.shared.config.power.stash else { return false }
            if !stashed.isEmpty { return await revealLatest() }
            guard let lastPeek else { return false }
            return await stash(lastPeek.edge, target: lastPeek.id)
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

    @discardableResult
    func save(name: String, reportFailure: Bool = true) async -> Bool {
        let snap = displays
        let windows = await candidates(in: snap)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = DisplayProfile(name: trimmed.isEmpty ? Date.now.formatted() : trimmed,
                                     displays: snap, windows: windows)
        guard !profile.entries.isEmpty, displays.signature == snap.signature else {
            if reportFailure { NSSound.beep() }
            return false
        }
        profiles.removeAll { $0.name == profile.name && $0.signature == profile.signature }
        profiles.insert(profile, at: 0)
        return true
    }

    func delete(_ profile: DisplayProfile) {
        profiles.removeAll { $0.id == profile.id }
    }

    @discardableResult
    func restore(_ selected: DisplayProfile? = nil, automatic: Bool = false) async -> Bool {
        let snap = displays
        guard let profile = selected ?? profiles.first(where: { $0.signature == snap.signature }) else { return false }
        let windows = await candidates(in: snap)
        guard !Task.isCancelled, snap.signature == displays.signature,
              !automatic || SettingsStore.shared.config.power.autoRestore,
              let plan = profile.plan(displays: displays, windows: windows) else { return false }
        return await WindowEngine.shared.commit(plan: plan)
    }

    func screenChanged(fromWake: Bool = false) {
        pendingWake = pendingWake || fromWake
        debounce?.cancel()
        debounce = Task {
            do { try await Task.sleep(for: .milliseconds(1300)) } catch { return }
            let snapshot = DisplayCache.shared.refresh()
            guard !snapshot.displays.isEmpty else { return }
            let shouldRestore = snapshot.shouldRestore(after: lastSignature, fromWake: pendingWake)
            pendingWake = false
            lastSignature = snapshot.signature
            guard shouldRestore else { return }
            stashEpoch &+= 1
            lastPeek = nil
            if !stashed.isEmpty { await recoverPending(stashed) }
            if !Task.isCancelled && SettingsStore.shared.config.power.autoRestore { await restore(automatic: true) }
        }
    }

    // Keep only the latest pointer while an AX write is pending. A quick mouse-up
    // can arrive even before hit-testing finishes, so retain the final sample.
    private final class DragSession {
        var cancelled = false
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
                var moved = false
                for await point in session.points.stream {
                    guard !Task.isCancelled, !session.cancelled else { break }
                    let target = gesture.frame(from: frame, to: point)
                    let plan = placement(window.id, target)
                    if let applied = await AXExecutor.shared.applyAsync(plan: plan).first, applied.2 != frame {
                        moved = true
                    }
                }
                guard moved else { return }
                if session.cancelled {
                    _ = await AXExecutor.shared.applyAsync(plan: placement(window.id, frame))
                } else {
                    WindowEngine.shared.recordDrag(window.id, from: frame)
                }
            }
        case .modifierCancel:
            currentDrag?.cancelled = true
            currentDrag?.points.continuation.finish()
            currentDrag = nil
        case .modifierEnd(let point, _):
            currentDrag?.points.continuation.yield(point)
            currentDrag?.points.continuation.finish()
            currentDrag = nil
        case .tapDisabledReset:
            currentDrag?.worker?.cancel()
            currentDrag = nil
        case .mouseDown(let point, _, _, _):
            if stashed.contains(where: { $0.strip.contains(point) }) {
                Task { _ = await revealLatest(at: point) }
            }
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

    private struct StashRecord: Codable, Sendable, Equatable {
        let owner: AppInstanceID
        let id: WindowID
        let original: CGRect
        let screen: String
        let edge: StashEdge
        let strip: CGRect
    }

    private func stash(_ edge: StashEdge, target: WindowID? = nil) async -> Bool {
        let snapshot = displays, epoch = stashEpoch
        guard SettingsStore.shared.config.power.stash else { return false }
        let window = await AXExecutor.shared.run {
            if let target { return WindowIndex.shared.visibleWindows(displays: snapshot).first { $0.id == target } }
            return AXExecutor.shared.focusedWindow(displays: snapshot)
        }
        guard epoch == stashEpoch, SettingsStore.shared.config.power.stash,
              // Synthetic AX handles cannot be resolved after a process restart.
              let window, window.cgID != nil, let frame = window.frame, !window.state.isFullscreen,
              !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID, in: .snapping),
              let display = snapshot.display(for: frame) else { return false }
        if let previous = stashed.first(where: { $0.id == window.id }) {
            if previous.edge.matches(frame, strip: previous.strip) {
                return await reveal(previous, focus: true) == .restored
            }
            stashed.removeAll { $0 == previous }
        }
        let tucked = edge.tucked(frame, in: display.workArea)
        // Never park a window across the seam onto a neighboring screen.
        guard !snapshot.displays.contains(where: { $0.id != display.id && $0.bounds.intersects(tucked) })
        else { return false }
        let entry = StashRecord(owner: window.owner, id: window.id, original: frame, screen: display.uuid,
                                edge: edge, strip: tucked.intersection(display.workArea))
        stashed.append(entry)
        let plan = placement(entry.id, tucked)
        let rollback = placement(entry.id, frame)
        let applied = await withCheckedContinuation { continuation in
            stashQueue.async {
                let actual = AXExecutor.shared.apply(plan: plan).first?.2
                let valid = actual.map { edge.matches($0, strip: entry.strip) } ?? false
                if !valid {
                    // Some apps clamp their frame. Roll back a partial tuck on the same queue.
                    AXExecutor.shared.apply(plan: rollback)
                }
                continuation.resume(returning: valid)
            }
        }
        if !applied { stashed.removeAll { $0 == entry } }
        return applied
    }

    private enum Recovery: Sendable { case stale, restored, retry }

    // Validate and write in one serial operation, including when a tuck is still queued.
    private nonisolated static func recover(_ entry: StashRecord, plan: PlacementPlan,
                                            area: CGRect, focus: Bool) -> Recovery {
        guard let app = NSRunningApplication(processIdentifier: entry.id.pid),
              WindowIndex.shared.appInstance(for: app) == entry.owner else { return .stale }
        guard AXIsProcessTrusted() else { return .retry }
        let ax = AXExecutor.shared
        let resolved = ax.resolveElement(for: entry.id)
        guard let element = resolved.element else { return resolved.timedOut ? .retry : .stale }
        guard let frame = ax.readFrame(of: element) else { return .retry }
        guard entry.edge.matches(frame, strip: entry.strip) else { return .stale }
        for _ in 0..<2 {
            if let actual = ax.apply(plan: plan).first?.2,
               area.contains(CGPoint(x: actual.midX, y: actual.midY)) {
                if focus { _ = ax.execute(.focus(entry.id)) }
                return .restored
            }
        }
        return .retry
    }

    private func recoveryPlan(_ entry: StashRecord) -> (PlacementPlan, CGRect)? {
        guard let target = StashEdge.recovery(original: entry.original, screen: entry.screen, displays: displays),
              let screen = displays.display(for: target) else { return nil }
        return (placement(entry.id, target), screen.workArea)
    }

    private func reveal(_ entry: StashRecord, focus: Bool) async -> Recovery {
        guard let (plan, area) = recoveryPlan(entry) else { return .retry }
        let epoch = stashEpoch
        let result = await withCheckedContinuation { continuation in
            stashQueue.async {
                continuation.resume(returning: Self.recover(entry, plan: plan, area: area, focus: focus))
            }
        }
        if result != .retry { stashed.removeAll { $0 == entry } }
        if focus && result == .restored && epoch == stashEpoch { lastPeek = entry }
        return result
    }

    private func revealLatest(at point: CGPoint? = nil) async -> Bool {
        let epoch = stashEpoch
        for entry in stashed.reversed() where point.map(entry.strip.contains) ?? true {
            guard epoch == stashEpoch else { return false }
            let result = await reveal(entry, focus: true)
            if result != .stale { return result == .restored }
        }
        return false
    }

    func recoverStashes() {
        stashEpoch &+= 1
        lastPeek = nil
        guard !stashed.isEmpty else { return }
        let entries = stashed
        Task { await recoverPending(entries) }
    }

    private func recoverPending(_ entries: [StashRecord]) async {
        for entry in entries { _ = await reveal(entry, focus: false) }
    }

    // Only termination must wait synchronously for pending tucks and recovery.
    func restoreAll() {
        for entry in stashed {
            guard let (plan, area) = recoveryPlan(entry) else { continue }
            let result = stashQueue.sync { Self.recover(entry, plan: plan, area: area, focus: false) }
            if result != .retry { stashed.removeAll { $0 == entry } }
        }
    }
}

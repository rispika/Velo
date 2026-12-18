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
        case .safe(let action):
            SafeModeController.shared.set(action)
            return true
        case .present(let preset):
            return await SafeModeController.shared.present(preset)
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
            guard SettingsStore.shared.config.power.stash || SafeModeController.shared.enabled else { return false }
            if !stashed.isEmpty { return await revealLatest(option: NSEvent.modifierFlags.contains(.option)) }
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
        case .mouseDown(let point, let flags, _, _):
            if stashed.contains(where: { $0.strip.contains(point) }) {
                Task { _ = await revealLatest(at: point, option: flags.contains(.option)) }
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
                let batch = related(previous)
                guard NSEvent.modifierFlags.contains(.option) || !batch.contains(where: { locked($0) }) else { return false }
                return await restoreBatch(batch, focus: previous.id)
            }
            stashed.removeAll { $0 == previous }
        }
        return await stashGroup([window], edge: edge, screen: display)
    }

    func stashGroup(_ members: [WindowDescriptor], edge: StashEdge, screen: DisplayInfo,
                    groupID: String? = nil, protected: Bool = false) async -> Bool {
        guard !members.isEmpty, protected ? SafeModeController.shared.enabled : SettingsStore.shared.config.power.stash,
              displays.display(withID: screen.id) == screen else { return false }
        let records = members.compactMap { window -> StashRecord? in
            guard !stashed.contains(where: { $0.id == window.id }),
                  !SettingsStore.shared.isExcluded(bundleID: window.owner.bundleID, in: .snapping) else { return nil }
            return StashRecord(window: window, edge: edge, display: screen, displays: displays,
                               groupID: groupID, protected: protected)
        }
        guard records.count == members.count else { return false }
        if SafeModeController.shared.enabled {
            for window in members where SafeModeController.shared.policy.matches(window) {
                protectedIDs.insert(window.id)
            }
        }
        let jobs = records.map { record in
            (record, placement(record.id, edge.tucked(record.original, in: screen.workArea)),
             placement(record.id, record.original))
        }
        stashed.append(contentsOf: records)
        let failed = await withCheckedContinuation { (continuation: CheckedContinuation<Set<WindowID>?, Never>) in
            stashQueue.async {
                let ax = AXExecutor.shared
                for (index, job) in jobs.enumerated() {
                    let (entry, plan, _) = job
                    if let actual = ax.apply(plan: plan).first?.2, edge.matches(actual, strip: entry.strip) {
                        continue
                    }
                    // Include the failing write: an app may have partially clamped it.
                    var retry = Set<WindowID>()
                    for (record, _, rollback) in jobs.prefix(index + 1).reversed() {
                        var restored = false
                        for _ in 0..<2 {
                            if let actual = ax.apply(plan: rollback).first?.2,
                               abs(actual.minX - record.original.minX) <= 3,
                               abs(actual.minY - record.original.minY) <= 3 {
                                restored = true
                                break
                            }
                        }
                        if !restored { retry.insert(record.id) }
                    }
                    continuation.resume(returning: retry)
                    return
                }
                continuation.resume(returning: nil)
            }
        }
        if let failed {
            stashed.removeAll { records.contains($0) && !failed.contains($0.id) }
            return false
        }
        return true
    }

    private var protectedIDs = Set<WindowID>()
    private var classifyingTitles = false

    func isProtected(_ id: WindowID) -> Bool {
        protectedIDs.contains(id) || stashed.contains { $0.id == id && $0.safeModeProtected == true }
    }

    func hasProtectedWindow(pid: pid_t) -> Bool {
        protectedIDs.contains { $0.pid == pid }
    }

    func isStashed(_ id: WindowID) -> Bool { stashed.contains { $0.id == id } }
    private var originalGroups: [String: Set<WindowID>] = [:]

    func protect(_ policy: SafeModePolicy) async {
        classifyingTitles = policy.usesTitles
        defer { classifyingTitles = false }
        let snapshot = displays
        let windows = await AXExecutor.shared.run {
            let visible = WindowIndex.shared.visibleWindows(displays: snapshot)
            guard policy.usesTitles else { return visible.filter { policy.matches($0) } }
            var titles: [WindowID: WindowDescriptor] = [:]
            for pid in Set(visible.filter { $0.title?.isEmpty != false }.map(\.owner.pid)) {
                guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
                for win in AXExecutor.shared.windows(for: app, displays: snapshot) { titles[win.id] = win }
            }
            return visible.filter { policy.matches($0) || titles[$0.id].map { policy.matches($0) } == true }
        }
        guard !Task.isCancelled, SafeModeController.shared.enabled else { return }
        protectedIDs = Set(windows.map(\.id))
        let groups = windows.map { SnapGroupController.shared.group(for: $0.id) }
        for (window, group) in zip(windows, groups) {
            guard !Task.isCancelled, SafeModeController.shared.enabled else { return }
            guard let frame = window.frame, let screen = snapshot.display(for: frame),
                  !stashed.contains(where: { $0.id == window.id }) else { continue }
            if let group { originalGroups[group.id] = Set(group.members.map(\.id)) }
            for edge in StashEdge.allCases {
                guard !Task.isCancelled else { return }
                if await stashGroup([window], edge: edge, screen: screen, groupID: group?.id, protected: true) { break }
            }
        }
    }

    func restoreProtected() async {
        protectedIDs.removeAll()
        await recoverPending(stashed.filter { $0.safeModeProtected == true })
        originalGroups.removeAll()
    }

    private func locked(_ entry: StashRecord) -> Bool {
        let safe = SafeModeController.shared
        return safe.enabled && (classifyingTitles || isProtected(entry.id)
            || safe.policy.matches(entry.owner.bundleID))
    }

    private func related(_ entry: StashRecord) -> [StashRecord] {
        guard let group = entry.groupID else { return [entry] }
        return stashed.filter { $0.groupID == group && $0.safeModeProtected == entry.safeModeProtected }
    }

    private func restoreBatch(_ entries: [StashRecord], focus: WindowID?) async -> Bool {
        var restored = Set<WindowID>()
        for entry in entries where stashed.contains(entry) {
            if await reveal(entry, focus: entry.id == focus) == .restored { restored.insert(entry.id) }
        }
        if let group = entries.first?.groupID, !restored.isEmpty {
            restored.formUnion(originalGroups[group] ?? [])
            SnapGroupController.shared.placed(restored, byDivider: true)
        }
        return !restored.isEmpty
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

    private func revealLatest(at point: CGPoint? = nil, option: Bool) async -> Bool {
        for entry in stashed.reversed() where point.map(entry.strip.contains) ?? true {
            let entries = related(entry)
            guard option || !entries.contains(where: { locked($0) }) else { return false }
            return await restoreBatch(entries, focus: entry.id)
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
        for entry in entries where stashed.contains(entry) {
            let batch = related(entry)
            guard !batch.contains(where: { locked($0) }) else { continue }
            _ = await restoreBatch(batch, focus: nil)
        }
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

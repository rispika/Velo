import Cocoa
import VeloCore

/// Cmd-Tab Plus: MRU app switcher + per-app live window cards.
/// Renders a borderless glass `NSPanel` fed entirely by `TapIntent`s from `EventHub`.
@MainActor
public final class CommandTabPlusController {
    public static let shared = CommandTabPlusController()

    public var isActive: Bool { sessionGeneration != nil }

    private enum FocusRow { case apps, windows }

    // MARK: - MRU state (always maintained, even while inactive)

    private var mruPIDs: [pid_t] = []
    private var observers: [NSObjectProtocol] = []

    // MARK: - Session state

    private var sessionGeneration: UInt64?
    private var currentNavEpoch: UInt64 = 0
    private var selectedAppIndex = 0
    private var selectedWindowIndex = 0
    private var selectedPID: pid_t?
    private var selectedWindowID: WindowID?
    private var focusRow: FocusRow = .apps

    // MARK: - UI

    private var panel: CommandTabPanel?
    private var appCells: [(pid: pid_t, view: SwitcherAppCell)] = []
    private var windowCards: [(id: WindowID, view: WindowCardView)] = []

    // MARK: - Window data for the selected app

    private var flat = false
    private var loadingFlat = false
    private var pendingCommit = false
    private var query = ""
    private var allWindows: [WindowDescriptor] = []
    private var appNames: [pid_t: String] = [:]
    private var pageSize = 5
    private var currentPage: SwitcherPage {
        SwitcherPage(count: navigableWindowCount, selection: selectedWindowIndex, capacity: flat ? pageSize : 9)
    }
    private var windows: [WindowDescriptor] = []
    private var windowsPID: pid_t = 0
    private var windowLoadGen: UInt64 = 0
    /// One-shot seed delta (+1 / -1) applied to the focused window index once windows load (same-app ⌘` cycling).
    private var pendingWindowSeedDelta: Int?

    private init() {}

    // MARK: - Lifecycle

    public func start() {
        guard observers.isEmpty else { return }
        rebuildMRU()
        let wnc = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            observers.append(wnc.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshAppState() }
            })
        }
        observers.append(wnc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in self?.noteActivated(app) }
        })
        observers.append(wnc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in self?.noteLaunched(app) }
        })
        observers.append(wnc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in self?.noteTerminated(app) }
        })
    }

    public func stop() {
        for obs in observers { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
        observers.removeAll()
        dismiss()
        mruPIDs.removeAll()
    }

    // MARK: - Intent handling

    public func handleIntent(_ intent: TapIntent) {
        if PreviewDrag.shared.tracking {
            switch intent {
            case .cmdTabCancel, .tapDisabledReset: PreviewDrag.shared.cancel()
            default: return
            }
        }
        switch intent {
        case .cmdTabOpen(let reverse, let sameApp, let navEpoch, let generation):
            currentNavEpoch = navEpoch
            beginSession(generation: generation, reverse: reverse, sameApp: sameApp)
        case .cmdTabStep(let reverse, let sameApp, let navEpoch, let generation):
            guard generation == sessionGeneration else { return }
            currentNavEpoch = navEpoch
            step(reverse: reverse, sameApp: sameApp)
        case .cmdTabArrow(let direction, let navEpoch, let generation):
            guard generation == sessionGeneration else { return }
            currentNavEpoch = navEpoch
            arrow(direction)
        case .cmdTabSearch(let key, let generation):
            guard generation == sessionGeneration else { return }
            if key == 0x33 {
                guard !query.isEmpty else { return }
                query.removeLast()
                if query.isEmpty && !SettingsStore.shared.config.power.flat {
                    flat = false
                    loadingFlat = false
                    allWindows = []
                    windows = []
                    windowsPID = 0
                    windowLoadGen &+= 1
                    guard !apps().isEmpty else { dismiss(); return }
                    selectApp(at: min(selectedAppIndex, apps().count - 1), focus: .apps)
                    rebuildContent()
                    return
                }
            } else {
                let character = key == 0x31 ? " " : ShortcutBinding.keyLabel(for: UInt32(key))
                guard character.count == 1, query.count < 80 else { return }
                query += character.lowercased()
            }
            if !flat { loadFlat(seed: 0) }
            else { filterFlat(seed: 0) }
        case .cmdTabNumber(let num, let generation):
            guard generation == sessionGeneration else { return }
            number(num)
        case .cmdTabAction(let action, let generation):
            guard generation == sessionGeneration else { return }
            perform(action)
        case .cmdTabCommit(let generation):
            guard generation == sessionGeneration else { return }
            commit()
        case .cmdTabCancel(let generation):
            guard generation == sessionGeneration else { return }
            dismiss()
        case .tapDisabledReset:
            dismiss()
        default:
            break
        }
    }

    // MARK: - MRU bookkeeping

    private func rebuildMRU() {
        let running = WindowIndex.shared.regularRunningApps()
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var seen = Set<pid_t>()
        var ordered: [pid_t] = []
        if let frontPID, frontPID != ownPID, running.contains(where: { $0.processIdentifier == frontPID }) {
            ordered.append(frontPID)
            seen.insert(frontPID)
        }
        for pid in mruPIDs where !seen.contains(pid) && running.contains(where: { $0.processIdentifier == pid }) {
            ordered.append(pid)
            seen.insert(pid)
        }
        for app in running where seen.insert(app.processIdentifier).inserted {
            ordered.append(app.processIdentifier)
        }
        mruPIDs = ordered
    }

    private func noteActivated(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid > 0, app.activationPolicy == .regular, pid != ownPID, !app.isTerminated else { return }
        mruPIDs.removeAll { $0 == pid }
        mruPIDs.insert(pid, at: 0)
    }

    private func noteLaunched(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid > 0, app.activationPolicy == .regular, pid != ownPID else { return }
        mruPIDs.removeAll { $0 == pid }
        mruPIDs.insert(pid, at: 0)
    }

    private func noteTerminated(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        mruPIDs.removeAll { $0 == pid }
        if flat {
            appNames.removeValue(forKey: pid)
            allWindows.removeAll { $0.owner.pid == pid }
            filterFlat(seed: selectedWindowIndex)
            return
        }
        if windowsPID == pid {
            windows.removeAll(keepingCapacity: true)
            windowsPID = 0
            windowLoadGen &+= 1
            selectedWindowIndex = 0
            selectedWindowID = nil
            rebuildWindowRow()
        }
        if selectedPID == pid {
            selectedPID = nil
            selectedWindowID = nil
        }
        guard isActive else { return }
        rebuildContent()
        clampSelection()
    }

    private var ownPID: pid_t { ProcessInfo.processInfo.processIdentifier }

    private func apps() -> [NSRunningApplication] {
        let running = WindowIndex.shared.regularRunningApps()
        let excluded = SettingsStore.shared.excludedBundleIDSet(for: .commandTab)
        let byPID = RunningAppIndex.byPID(running.filter { !excluded.contains($0.bundleIdentifier ?? "") })
        let ordered = mruPIDs.compactMap { byPID[$0] }
        let safe = SafeModeController.shared
        guard safe.deferPrivate else { return ordered }
        return ordered.sorted { !safe.privateApp($0) && safe.privateApp($1) }
    }

    /// Resolve the selected app strictly by immutable `selectedPID` (never a drifting MRU index).
    private func currentApp() -> NSRunningApplication? {
        let list = apps()
        if let pid = selectedPID,
           let idx = list.firstIndex(where: { $0.processIdentifier == pid }) {
            selectedAppIndex = idx
            return list[idx]
        }
        return nil
    }

    /// Only the first 9 window cards are rendered, so navigation/dispatch must never exceed them.
    private var navigableWindowCount: Int { flat ? windows.count : min(windows.count, 9) }

    /// Keep `selectedWindowIndex` inside the rendered range, refresh `selectedWindowID`,
    /// and publish the navigable window count to `EventRouter` so invalid number keys keep tap ownership.
    private func syncWindowSelection() {
        let count = navigableWindowCount
        if count == 0 {
            selectedWindowIndex = 0
            selectedWindowID = nil
        } else {
            selectedWindowIndex = min(selectedWindowIndex, count - 1)
            selectedWindowID = windows[selectedWindowIndex].id
        }
        let rendered = currentPage.indices.count
        AppCoordinator.shared.setCmdTabWindowCount(isActive ? rendered : 0, navEpoch: isActive ? currentNavEpoch : 0)
    }

    /// Select the app at `index`, immediately dropping stale window cards/data for the previous app.
    private func selectApp(at index: Int, focus: FocusRow) {
        let list = apps()
        guard list.indices.contains(index) else { return }
        let pid = list[index].processIdentifier
        let changed = selectedPID != pid || windowsPID != pid
        selectedAppIndex = index
        selectedPID = pid
        focusRow = focus
        selectedWindowIndex = 0
        selectedWindowID = nil
        pendingWindowSeedDelta = nil
        if changed {
            windows.removeAll(keepingCapacity: true)
            windowsPID = 0
            windowLoadGen &+= 1
            AppCoordinator.shared.setCmdTabWindowCount(0, navEpoch: 0)
            rebuildWindowRow()
        } else if windowsPID == pid {
            // Same app stayed selected (e.g. single-app session pressing Tab):
            // immediately echo the new `currentNavEpoch` so valid number keys stay enabled!
            syncWindowSelection()
        }
        ensureWindowsLoaded()
    }

    /// After MRU mutations (e.g. app termination), re-anchor selection to a valid app.
    private func clampSelection() {
        let list = apps()
        guard !list.isEmpty else {
            selectedAppIndex = 0
            selectedPID = nil
            selectedWindowIndex = 0
            selectedWindowID = nil
            rebuildWindowRow()
            updateSelection()
            return
        }
        if selectedAppIndex >= list.count { selectedAppIndex = list.count - 1 }
        let pid = list[selectedAppIndex].processIdentifier
        if selectedPID != pid {
            selectApp(at: selectedAppIndex, focus: focusRow)
        } else {
            syncWindowSelection()
            updateSelection()
        }
    }

    // MARK: - Session lifecycle

    private func beginSession(generation: UInt64, reverse: Bool, sameApp: Bool) {
        if isActive { dismiss() }
        rebuildMRU()
        sessionGeneration = generation
        let count = apps().count
        if count == 0 {
            dismiss()
            return
        }
        let index: Int
        if sameApp {
            index = indexOfFrontmostApp() ?? 0
            // Seed window cycling relative to the currently focused window once windows load.
            pendingWindowSeedDelta = reverse ? -1 : 1
        } else if count <= 1 {
            index = 0
            pendingWindowSeedDelta = nil
        } else {
            let safe = SafeModeController.shared
            let work = apps().prefix { !safe.privateApp($0) }.count
            if safe.deferPrivate && work > 0 {
                let front = indexOfFrontmostApp()
                index = reverse ? work - 1 : (front == 0 && work > 1 ? 1 : 0)
            } else { index = reverse ? count - 1 : 1 }
            pendingWindowSeedDelta = nil
        }
        selectedAppIndex = index
        selectedPID = apps().indices.contains(index) ? apps()[index].processIdentifier : nil
        focusRow = sameApp ? .windows : .apps
        selectedWindowIndex = 0
        selectedWindowID = nil
        windows.removeAll(keepingCapacity: true)
        windowsPID = 0
        windowLoadGen &+= 1
        AppCoordinator.shared.setCmdTabWindowCount(0, navEpoch: 0)
        panel = CommandTabPanel()
        if SettingsStore.shared.config.power.flat && !sameApp {
            loadFlat(seed: reverse ? -1 : 1)
        } else {
            rebuildContent()
            ensureWindowsLoaded()
        }
    }

    private func indexOfFrontmostApp() -> Int? {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return apps().firstIndex { $0.processIdentifier == front }
    }

    private func loadFlat(seed: Int) {
        flat = true
        loadingFlat = true
        allWindows = []
        AppCoordinator.shared.setCmdTabWindowCount(0, navEpoch: 0)
        selectedWindowIndex = seed
        focusRow = .windows
        windows = []
        windowsPID = 0
        windowLoadGen &+= 1
        let generation = windowLoadGen
        let snapshot = DisplayCache.shared.snapshot
        let point = ScreenGeometry.appKitToQuartz(NSEvent.mouseLocation, appKitFlipY: snapshot.appKitFlipY)
        let width = snapshot.display(containing: point)?.workArea.width ?? 1024
        pageSize = SwitcherLayout.pageCapacity(workWidth: width)
        let list = apps()
        let pids = list.map(\.processIdentifier)
        appNames = RunningAppIndex.namesByPID(list)
        rebuildContent()
        Task {
            let results = await withTaskGroup(of: (Int, [WindowDescriptor]).self) { group in
                for (index, pid) in pids.enumerated() {
                    group.addTask {
                        let wins = await AXExecutor.shared.runForApp(pid: pid) { () -> [WindowDescriptor] in
                            guard let app = NSRunningApplication(processIdentifier: pid) else { return [] }
                            return AXExecutor.shared.windows(for: app, displays: snapshot, standardOnly: true)
                        }
                        return (index, wins)
                    }
                }
                var ordered = Array(repeating: [WindowDescriptor](), count: pids.count)
                for await (index, wins) in group { ordered[index] = wins }
                return ordered.flatMap { $0 }
            }
            guard generation == windowLoadGen, isActive else { return }
            loadingFlat = false
            allWindows = results.filter { appNames[$0.owner.pid] != nil }
            let safe = SafeModeController.shared
            if safe.deferPrivate {
                allWindows.sort { !safe.protects($0) && safe.protects($1) }
                let work = allWindows.prefix { !safe.protects($0) }.count
                if work > 0 && abs(selectedWindowIndex) == 1 {
                    selectedWindowIndex = selectedWindowIndex < 0 ? work - 1 : 1 % work
                }
            }
            filterFlat(seed: selectedWindowIndex)
            if pendingCommit { commit() }
        }
    }

    private func filterFlat(seed: Int) {
        windows = allWindows.filter {
            Switcher.matches(query, app: appNames[$0.owner.pid] ?? $0.owner.bundleID, title: SafeModeController.shared.protects($0) ? nil : $0.title)
        }
        selectedWindowIndex = seed
        if !loadingFlat {
            let count = max(1, windows.count)
            selectedWindowIndex = ((seed % count) + count) % count
            selectedPID = windows.isEmpty ? nil : windows[selectedWindowIndex].owner.pid
            windowsPID = selectedPID ?? 0
            syncWindowSelection()
        }
        rebuildContent()
    }

    func dismiss() {
        flat = false
        loadingFlat = false
        pendingCommit = false
        query = ""
        allWindows = []
        appNames = [:]
        sessionGeneration = nil
        AppCoordinator.shared.setCmdTabWindowCount(0, navEpoch: 0)
        panel?.orderOut(nil)
        panel = nil
        appCells.removeAll()
        windowCards.removeAll()
        windows.removeAll(keepingCapacity: true)
        windowsPID = 0
        windowLoadGen &+= 1
        selectedPID = nil
        selectedWindowID = nil
        pendingWindowSeedDelta = nil
    }

    // MARK: - Navigation

    private func step(reverse: Bool, sameApp: Bool) {
        if flat {
            filterFlat(seed: selectedWindowIndex + (reverse ? -1 : 1))
            return
        }
        if sameApp {
            focusRow = .windows
            guard navigableWindowCount > 0 else { ensureWindowsLoaded(); updateSelection(); return }
            let n = navigableWindowCount
            selectedWindowIndex = (selectedWindowIndex + (reverse ? n - 1 : 1)) % n
            syncWindowSelection()
        } else {
            let n = apps().count
            guard n > 0 else { return }
            selectApp(at: (selectedAppIndex + (reverse ? n - 1 : 1)) % n, focus: .apps)
        }
        updateSelection()
    }

    private func arrow(_ direction: CardinalDirection) {
        if flat {
            let distance = direction == .up || direction == .down ? pageSize : 1
            filterFlat(seed: selectedWindowIndex + (direction == .left || direction == .up ? -distance : distance))
            return
        }
        switch direction {
        case .left, .right:
            let delta = direction == .left ? -1 : 1
            switch focusRow {
            case .apps:
                let n = apps().count
                guard n > 0 else { return }
                selectApp(at: (selectedAppIndex + delta + n) % n, focus: .apps)
                updateSelection()
                return
            case .windows:
                guard navigableWindowCount > 0 else {
                    if let pid = selectedPID, windowsPID == pid { syncWindowSelection() }
                    return
                }
                let n = navigableWindowCount
                selectedWindowIndex = (selectedWindowIndex + delta + n) % n
                syncWindowSelection()
            }
        case .up:
            focusRow = .apps
        case .down:
            focusRow = .windows
            ensureWindowsLoaded()
        }
        updateSelection()
    }

    private func number(_ num: Int) {
        guard query.isEmpty, let index = currentPage.index(for: num) else { return }
        selectedWindowIndex = index
        if flat { commit(); return }
        focusRow = .windows
        syncWindowSelection()
        commitWindowAt(selectedWindowIndex)
    }

    private func perform(_ action: CmdTabKeyAction) {
        guard let app = currentApp() else { return }
        switch action {
        case .closeWindow:
            guard let pid = selectedPID,
                  windowsPID == pid,
                  selectedWindowIndex < navigableWindowCount,
                  windows.indices.contains(selectedWindowIndex) else { return }
            let win = windows[selectedWindowIndex]
            let gen = windowLoadGen
            let session = sessionGeneration
            Task { @MainActor in
                // Re-verify selection identity: the app/windows may have changed while queued.
                guard self.sessionGeneration == session,
                      self.windowLoadGen == gen,
                      self.selectedPID == pid,
                      self.windows.contains(where: { $0.id == win.id }) else { return }
                _ = await WindowEngine.shared.executeCommand(.close(win.id))
                if self.flat && self.sessionGeneration == session { self.loadFlat(seed: self.selectedWindowIndex) }
                else if self.sessionGeneration == session { await self.reloadWindowsForCurrentApp() }
            }
        case .quitApp:
            // Do NOT remove the PID optimistically: `didTerminateApplicationNotification`
            // removes it only when termination actually succeeds (a cancelled quit keeps the app).
            let pid = app.processIdentifier
            Task { @MainActor in
                guard let live = NSRunningApplication(processIdentifier: pid), live.isTerminated == false else { return }
                _ = await WindowEngine.shared.executeCommand(.quitApp(WindowIndex.shared.appInstance(for: live)))
            }
            refreshAppState()
        case .hideApp:
            if app.isHidden { app.unhide() } else { app.hide() }
            refreshAppState()
        }
    }

    private func commit() {
        guard !PreviewDrag.shared.tracking else { return }
        if flat {
            if loadingFlat { pendingCommit = true; return }
            guard windows.indices.contains(selectedWindowIndex) else { dismiss(); return }
            let win = windows[selectedWindowIndex]
            dismiss()
            NSRunningApplication(processIdentifier: win.owner.pid)?.unhide()
            Task { await SnapGroupController.shared.activate(win.id) }
            return
        }
        guard let app = currentApp() else { dismiss(); return }
        let pid = app.processIdentifier
        // Snapshot the target BEFORE dismissing so releasing ⌘ always commits,
        // even though the session state is torn down immediately.
        let winIndex = selectedWindowIndex
        let snapshotWindows = windowsPID == pid ? windows : nil
        let wasHidden = app.isHidden
        if wasHidden { app.unhide() }
        dismiss()
        Task { @MainActor in
            var resolved = snapshotWindows
            if resolved == nil {
                let snap = DisplayCache.shared.snapshot
                resolved = await AXExecutor.shared.run { () -> [WindowDescriptor] in
                    guard let live = NSRunningApplication(processIdentifier: pid) else { return [] }
                    return AXExecutor.shared.windows(for: live, displays: snap)
                }
            }
            let wins = orderedWindows(resolved ?? [])
            if !wins.isEmpty {
                let win = wins[min(winIndex, wins.count - 1)]
                await SnapGroupController.shared.activate(win.id)
            } else if let live = NSRunningApplication(processIdentifier: pid) {
                live.activate(options: [.activateAllWindows])
            }
        }
    }

    private func commitWindowAt(_ index: Int) {
        // Synchronous identity check BEFORE dispatch: `windows` must belong to the
        // currently selected app and the index must reference a rendered card (<= 9).
        guard let app = currentApp(),
              let pid = selectedPID, pid == app.processIdentifier,
              windowsPID == pid,
              index >= 0, index < navigableWindowCount else { return }
        let win = windows[index]
        if app.isHidden { app.unhide() }
        dismiss()
        Task { @MainActor in
            await SnapGroupController.shared.activate(win.id)
        }
    }

    // MARK: - Window loading

    private func orderedWindows(_ windows: [WindowDescriptor]) -> [WindowDescriptor] {
        let safe = SafeModeController.shared
        guard safe.deferPrivate else { return windows }
        return windows.sorted { !safe.protects($0) && safe.protects($1) }
    }

    private func ensureWindowsLoaded() {
        guard let app = currentApp(), let pid = selectedPID, app.processIdentifier == pid else {
            windows.removeAll(keepingCapacity: true)
            windowsPID = 0
            rebuildWindowRow()
            return
        }
        guard windowsPID != pid else { return }
        windowLoadGen &+= 1
        let gen = windowLoadGen
        let session = sessionGeneration
        let seedDelta = pendingWindowSeedDelta
        Task { @MainActor in
            let snap = DisplayCache.shared.snapshot
            let wins = await AXExecutor.shared.run { () -> [WindowDescriptor] in
                guard let live = NSRunningApplication(processIdentifier: pid) else { return [] }
                return AXExecutor.shared.windows(for: live, displays: snap)
            }
            guard self.sessionGeneration == session,
                  self.windowLoadGen == gen,
                  self.selectedPID == pid else { return }
            let ordered = orderedWindows(wins)
            var seedIndex: Int?
            if let delta = seedDelta, !wins.isEmpty {
                self.pendingWindowSeedDelta = nil
                let focusedID = await AXExecutor.shared.run {
                    AXExecutor.shared.focusedWindow(displays: snap)?.id
                }
                if let focusedID, let fidx = ordered.firstIndex(where: { $0.id == focusedID }) {
                    let n = wins.count
                    seedIndex = (fidx + delta + n) % n
                }
            }
            guard self.sessionGeneration == session,
                  self.windowLoadGen == gen,
                  self.selectedPID == pid else { return }
            self.windows = ordered
            self.windowsPID = pid
            if let seedIndex {
                self.selectedWindowIndex = seedIndex
            }
            self.syncWindowSelection()
            self.rebuildWindowRow()
        }
    }

    private func reloadWindowsForCurrentApp() async {
        guard let app = currentApp(), let pid = selectedPID, app.processIdentifier == pid else { return }
        let gen = sessionGeneration
        let loadGen = windowLoadGen
        let snap = DisplayCache.shared.snapshot
        let wins = await AXExecutor.shared.run { () -> [WindowDescriptor] in
            guard let live = NSRunningApplication(processIdentifier: pid) else { return [] }
            return AXExecutor.shared.windows(for: live, displays: snap)
        }
        guard self.sessionGeneration == gen,
              self.windowLoadGen == loadGen,
              self.selectedPID == pid,
              self.windowsPID == pid else { return }
        self.windows = orderedWindows(wins)
        self.syncWindowSelection()
        self.rebuildWindowRow()
    }

    // MARK: - Panel & content

    private func rebuildContent() {
        guard panel != nil else { return }
        appCells.removeAll()
        if !flat {
            let list = apps()
            appNames = RunningAppIndex.namesByPID(list)
            for app in list {
                let pid = app.processIdentifier
                let cell = SwitcherAppCell()
                cell.onClick = { [weak self] in
                    guard let self, let index = self.apps().firstIndex(where: { $0.processIdentifier == pid }) else { return }
                    self.selectApp(at: index, focus: .apps)
                    self.updateSelection()
                }
                appCells.append((pid, cell))
            }
        }
        rebuildWindowRow()
    }

    private func configure(_ cell: SwitcherAppCell, for app: NSRunningApplication) {
        let state = SwitcherAppState(hidden: app.isHidden, active: app.isActive,
                                     windowCount: windowsPID == app.processIdentifier ? windows.count : nil,
                                     protected: SafeModeController.shared.enabled &&
                                        (SafeModeController.shared.privateApp(app) ||
                                         windows.contains { $0.owner.pid == app.processIdentifier && SafeModeController.shared.protects($0) }))
        cell.configure(app: app, state: state)
    }

    private func refreshAppState() {
        guard isActive, !flat else { return }
        let running = RunningAppIndex.byPID(apps())
        for (pid, cell) in appCells {
            if let app = running[pid] { configure(cell, for: app) }
        }
    }

    private func rebuildWindowRow() {
        guard let panel else { return }
        let snap = DisplayCache.shared.snapshot
        let mouse = ScreenGeometry.appKitToQuartz(NSEvent.mouseLocation, appKitFlipY: snap.appKitFlipY)
        let display = snap.display(containing: mouse) ?? snap.primary
        let pixel = 1 / max(1, display?.backingScale ?? 2)
        let page = currentPage
        let layout = SwitcherLayout(flat: flat, appCount: appCells.count, visibleWindows: page.indices.count,
                                    workWidth: display?.workArea.width ?? 1024)
        let width = ScreenGeometry.switcherWidth(fitting: layout.panelWidth, display: display)
        let footer = SwitcherStyle.footer(width: width, page: flat ? page : nil, total: windows.count, pixel: pixel)
        let search = flat || !query.isEmpty
        let stageY = footer.frame.height + 14
        let headerY = stageY + 164 + 14
        let size = NSSize(width: width, height: headerY + (search ? 64 : 114) + (SafeModeController.shared.enabled ? 28 : 0))
        let area = display.map { ScreenGeometry.quartzToAppKit($0.workArea, appKitFlipY: snap.appKitFlipY) }
            ?? NSScreen.main?.visibleFrame ?? NSRect(origin: .zero, size: size)
        let y = min(area.maxY - size.height, area.midY + area.height * 0.22 - size.height / 2)
        let frame = NSRect(x: floor(area.midX - width / 2), y: floor(max(area.minY, y)), width: width, height: size.height)
        let firstShow = !panel.isVisible
        panel.setFrame(frame, display: false)
        let canvas = panel.canvas
        canvas.frame = NSRect(origin: .zero, size: size)
        canvas.layer?.borderWidth = pixel
        canvas.subviews = [footer]
        if SafeModeController.shared.enabled {
            let banner = SwitcherStyle.chip(L10n.text("safe.enabled"), tint: .systemGreen)
            banner.setFrameOrigin(NSPoint(x: (width - banner.frame.width) / 2, y: size.height - 26))
            canvas.addSubview(banner)
        }
        SwitcherStyle.separator(in: canvas, y: headerY, pixel: pixel)
        if search {
            let bar = SwitcherStyle.searchBar(width: width - 36, query: query, matches: loadingFlat ? nil : windows.count)
            bar.setFrameOrigin(NSPoint(x: 18, y: headerY + 13))
            canvas.addSubview(bar)
        } else {
            refreshAppState()
            let viewport = NSRect(x: (width - layout.appViewport) / 2, y: headerY + 13,
                                  width: layout.appViewport, height: 88)
            panel.appRail.arrange(appCells.map(\.view), contentWidth: layout.appContent, viewport: viewport)
            canvas.addSubview(panel.appRail)
        }

        windowCards.removeAll()
        if layout.mode == .empty {
            let loading = flat ? loadingFlat : windowsPID == 0
            let key = loading ? "switcher.loadingWindows" : (flat ? "switcher.noMatches" : "switcher.noWindows")
            let label = SwitcherStyle.label(L10n.text(key), size: 13, color: SwitcherStyle.secondary)
            label.setFrameOrigin(NSPoint(x: floor((width - label.frame.width) / 2), y: stageY + 74))
            canvas.addSubview(label)
        } else {
            for index in page.indices {
                let win = windows[index]
                let digit = page.shortcut(for: index, searching: !query.isEmpty)
                let card = makeWindowCard(win, digit: digit, layout: layout, pixel: pixel)
                windowCards.append((win.id, card))
            }
            let viewport = NSRect(x: 18, y: stageY, width: width - 36, height: 164)
            panel.windowRail.arrange(windowCards.map(\.view), contentWidth: layout.windowContent, viewport: viewport)
            canvas.addSubview(panel.windowRail)
        }
        updateSelection(animated: !firstShow)
        if firstShow { panel.orderFrontRegardless() }
    }

    private func makeWindowCard(_ win: WindowDescriptor, digit: Int?, layout: SwitcherLayout, pixel: CGFloat) -> WindowCardView {
        let card = WindowCardView()
        SnapGroupController.shared.attach(to: card, id: win.id)
        let pid = win.owner.pid
        let display = DisplayCache.shared.snapshot.displays.firstIndex { $0.id == win.displayID }
        let fallback = NSRunningApplication(processIdentifier: pid)?.bundleURL?.deletingPathExtension().lastPathComponent
        card.descriptor = win
        let safe = SafeModeController.shared
        let title = safe.protects(win) ? safe.policy.redactedTitle(appName: appNames[pid] ?? fallback ?? win.owner.bundleID) : win.title
        let caption = SwitcherCaption(title: title, localizedName: appNames[pid],
                                      fallbackName: fallback,
                                      bundleID: win.owner.bundleID, display: display.map { L10n.format("switcher.display", $0 + 1) })
        let hero = layout.mode == .singleWindowHero
        card.configure(caption: caption, digit: digit, hero: hero, width: hero ? layout.windowContent : SwitcherLayout.cardWidth,
                       group: SnapGroupController.shared.badge(win.id, separator: ""),
                       minimized: win.state.isMinimized, pixel: pixel)
        let cache = ThumbnailCache.shared
        let target = hero ? CGSize(width: 240, height: 148) : CGSize(width: 176, height: 110)
        if safe.protects(win) {
            safe.mask(card.imageView, pid: pid)
        } else if let cgID = win.cgID, cgID != 0 {
            let warm = cache.cachedThumbnail(for: cgID, targetSize: target)
            card.imageView.image = warm ?? cache.appIcon(for: pid)
            if warm == nil || !cache.isWarmEntryFresh(for: cgID, targetSize: target) {
                Task { @MainActor [weak card] in
                    let image = await cache.thumbnail(for: win, targetSize: target)
                    card?.imageView.image = image
                }
            }
        } else {
            card.imageView.image = cache.appIcon(for: pid)
        }
        card.onClick = { [weak self] in
            guard let self, self.flat || self.selectedPID == pid,
                  let index = self.windows.firstIndex(where: { $0.id == win.id }),
                  self.currentPage.indices.contains(index) else { return }
            self.selectedWindowIndex = index
            if self.flat { self.commit(); return }
            self.focusRow = .windows
            self.syncWindowSelection()
            self.commitWindowAt(index)
        }
        return card
    }

    private func updateSelection(animated: Bool = true) {
        for (pid, cell) in appCells {
            cell.selected = pid == selectedPID
            if cell.selected { panel?.appRail.reveal(cell, animated: animated) }
        }
        for (id, card) in windowCards {
            card.selected = focusRow == .windows && id == selectedWindowID
            if id == selectedWindowID { panel?.windowRail.reveal(card, animated: animated) }
        }
    }
}

/// Borderless, non-activating glass panel for the Cmd-Tab Plus switcher.
private final class CommandTabPanel: NSPanel {
    let canvas = NSView()
    let appRail = SwitcherRail()
    let windowRail = SwitcherRail()

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false

        let visual = NSVisualEffectView()
        visual.material = .hudWindow
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 18
        visual.layer?.masksToBounds = true
        appearance = NSAppearance(named: .darkAqua)
        acceptsMouseMovedEvents = true
        SwitcherStyle.surface(canvas, color: NSColor(white: 0.09, alpha: 0.70), radius: 18,
                              stroke: .white.withAlphaComponent(0.22), line: 1)
        visual.addSubview(canvas)
        contentView = visual
    }
}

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
    private var appRow: NSStackView?
    private var windowRow: NSStackView?
    private var rootStack: NSStackView?
    private var appCells: [(pid: pid_t, view: ClickableView)] = []
    private var windowCards: [(id: WindowID, view: WindowCardView)] = []

    // MARK: - Window data for the selected app

    private var flat = false
    private var loadingFlat = false
    private var pendingCommit = false
    private var query = ""
    private var allWindows: [WindowDescriptor] = []
    private var appNames: [pid_t: String] = [:]
    private var pageSize = 5
    private var pageStart: Int { flat && !loadingFlat ? selectedWindowIndex / pageSize * pageSize : 0 }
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
        for app in running where !seen.contains(app.processIdentifier) {
            ordered.append(app.processIdentifier)
        }
        mruPIDs = ordered
    }

    private func noteActivated(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != ownPID, !app.isTerminated else { return }
        mruPIDs.removeAll { $0 == pid }
        mruPIDs.insert(pid, at: 0)
    }

    private func noteLaunched(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != ownPID else { return }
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
        var byPID: [pid_t: NSRunningApplication] = [:]
        let excluded = SettingsStore.shared.excludedBundleIDSet(for: .commandTab)
        for app in running where !excluded.contains(app.bundleIdentifier ?? "") { byPID[app.processIdentifier] = app }
        return mruPIDs.compactMap { byPID[$0] }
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
        let rendered = flat ? min(pageSize, count - pageStart) : count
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
            index = reverse ? count - 1 : 1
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
        showPanel()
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
        pageSize = max(1, min(9, Int((width - 100) / 178)))
        let list = apps()
        let pids = list.map(\.processIdentifier)
        appNames = Dictionary(uniqueKeysWithValues: list.map { ($0.processIdentifier, $0.localizedName ?? "") })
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
            filterFlat(seed: selectedWindowIndex)
            if pendingCommit { commit() }
        }
    }

    private func filterFlat(seed: Int) {
        windows = allWindows.filter {
            Switcher.matches(query, app: appNames[$0.owner.pid] ?? $0.owner.bundleID, title: $0.title)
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
        appRow = nil
        windowRow = nil
        rootStack = nil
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
        guard num >= 1, num <= navigableWindowCount else { return }
        selectedWindowIndex = pageStart + num - 1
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
            rebuildAppRow()
        case .hideApp:
            if app.isHidden { app.unhide() } else { app.hide() }
            rebuildAppRow()
        }
    }

    private func commit() {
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
            let wins = resolved ?? []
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
            var seedIndex: Int?
            if let delta = seedDelta, !wins.isEmpty {
                self.pendingWindowSeedDelta = nil
                let focusedID = await AXExecutor.shared.run {
                    AXExecutor.shared.focusedWindow(displays: snap)?.id
                }
                if let focusedID, let fidx = wins.firstIndex(where: { $0.id == focusedID }) {
                    let n = wins.count
                    seedIndex = (fidx + delta + n) % n
                }
            }
            guard self.sessionGeneration == session,
                  self.windowLoadGen == gen,
                  self.selectedPID == pid else { return }
            self.windows = wins
            self.windowsPID = pid
            if let seedIndex {
                self.selectedWindowIndex = seedIndex
            }
            self.syncWindowSelection()
            self.rebuildWindowRow()
            self.updateSelection()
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
        self.windows = wins
        self.syncWindowSelection()
        self.rebuildWindowRow()
        self.updateSelection()
    }

    private func applyThumbnail(_ image: NSImage, to windowID: WindowID) {
        windowCards.first(where: { $0.id == windowID })?.view.setThumbnail(image)
    }

    // MARK: - Panel & content

    private func showPanel() {
        if panel == nil {
            panel = CommandTabPanel()
        }
        guard let panel else { return }
        panel.orderFrontRegardless()
    }

    private func searchPill() -> NSStackView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        let text = NSTextField(labelWithString: query.isEmpty ? L10n.text("switcher.search") : query)
        text.font = .systemFont(ofSize: 14, weight: .medium)
        text.textColor = query.isEmpty ? .secondaryLabelColor : .labelColor
        text.lineBreakMode = .byTruncatingHead
        text.widthAnchor.constraint(lessThanOrEqualToConstant: 320).isActive = true
        let pill = NSStackView(views: [icon, text])
        pill.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 15
        pill.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        return pill
    }

    private func rebuildContent() {
        guard let panel, let content = panel.contentView else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        appCells.removeAll()
        windowCards.removeAll()

        let appStack = NSStackView()
        appStack.orientation = .horizontal
        appStack.spacing = 10
        appStack.alignment = .centerY
        appStack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        appStack.translatesAutoresizingMaskIntoConstraints = false

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false

        let winStack = NSStackView()
        winStack.orientation = .horizontal
        winStack.spacing = 10
        winStack.alignment = .top
        winStack.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 14, right: 18)
        winStack.translatesAutoresizingMaskIntoConstraints = false
        windowRow = winStack

        let hint = NSTextField(labelWithString: L10n.text("switcher.hint"))
        hint.textColor = .tertiaryLabelColor
        hint.font = .systemFont(ofSize: 11)
        hint.alignment = .center
        hint.translatesAutoresizingMaskIntoConstraints = false

        if flat {
            let end = min(pageStart + pageSize, windows.count)
            let range = windows.isEmpty ? "0" : "\(pageStart + 1)–\(end)"
            hint.stringValue = "  \(range) / \(windows.count)   ·   ← →   ↑ ↓   ·   ⏎   Esc"
            hint.lineBreakMode = .byTruncatingMiddle
        }
        let vstack = NSStackView(views: flat ? [searchPill(), winStack, hint] : [appStack, sep, winStack, hint])
        vstack.orientation = .vertical
        vstack.alignment = flat ? .centerX : .leading
        if flat { vstack.edgeInsets.top = 12 }
        vstack.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(vstack)
        NSLayoutConstraint.activate([
            vstack.topAnchor.constraint(equalTo: content.topAnchor),
            vstack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            vstack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            vstack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        appRow = flat ? nil : appStack
        rootStack = vstack
        rebuildAppRow()
        rebuildWindowRow()
        layoutPanel()
        updateSelection()
    }

    private func rebuildAppRow() {
        guard let appRow else { return }
        for v in appRow.arrangedSubviews { appRow.removeArrangedSubview(v); v.removeFromSuperview() }
        appCells.removeAll()
        for app in apps() {
            let cell = makeAppCell(app)
            appRow.addArrangedSubview(cell)
            appCells.append((app.processIdentifier, cell))
        }
        layoutPanel()
    }

    private func rebuildWindowRow() {
        guard let windowRow else { return }
        for v in windowRow.arrangedSubviews { windowRow.removeArrangedSubview(v); v.removeFromSuperview() }
        windowCards.removeAll()

        let list = Array(windows.dropFirst(max(0, pageStart)).prefix(flat ? pageSize : 9))
        if list.isEmpty {
            let label = NSTextField(labelWithString: (flat ? loadingFlat : windowsPID == 0) ? L10n.text("switcher.loadingWindows") : L10n.text(flat ? "switcher.noMatches" : "switcher.noWindows"))
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 12)
            label.translatesAutoresizingMaskIntoConstraints = false
            windowRow.addArrangedSubview(label)
            layoutPanel()
            return
        }

        for (idx, win) in list.enumerated() {
            let card = makeWindowCard(win, index: idx)
            windowRow.addArrangedSubview(card)
            windowCards.append((win.id, card))
        }
        layoutPanel()
    }

    private func makeAppCell(_ app: NSRunningApplication) -> ClickableView {
        let cell = ClickableView()
        cell.wantsLayer = true
        cell.layer?.cornerRadius = 10
        let pid = app.processIdentifier
        cell.onClick = { [weak self] in
            guard let self else { return }
            guard let idx = self.apps().firstIndex(where: { $0.processIdentifier == pid }) else { return }
            self.selectApp(at: idx, focus: .apps)
            self.updateSelection()
        }

        let pill = NSView()
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 12
        pill.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        pill.layer?.borderWidth = 1.5
        pill.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        pill.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(pill)
        cell.pillView = pill

        let icon = NSImageView(image: app.icon ?? ThumbnailCache.shared.appIcon(for: pid))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(icon)

        let name = NSTextField(labelWithString: app.localizedName ?? L10n.text("switcher.appFallback"))
        name.font = .systemFont(ofSize: 10, weight: .medium)
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingTail
        name.alignment = .center
        name.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(name)

        let hiddenDot = NSView()
        hiddenDot.wantsLayer = true
        hiddenDot.layer?.cornerRadius = 3
        hiddenDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        hiddenDot.isHidden = !app.isHidden
        hiddenDot.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(hiddenDot)
        cell.hiddenDot = hiddenDot

        NSLayoutConstraint.activate([
            cell.widthAnchor.constraint(equalToConstant: 64),
            cell.heightAnchor.constraint(equalToConstant: 78),
            pill.topAnchor.constraint(equalTo: cell.topAnchor),
            pill.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            pill.bottomAnchor.constraint(equalTo: name.topAnchor, constant: -4),
            icon.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            icon.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
            icon.widthAnchor.constraint(equalToConstant: 48),
            icon.heightAnchor.constraint(equalToConstant: 48),
            name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            name.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            name.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
            hiddenDot.topAnchor.constraint(equalTo: cell.topAnchor, constant: 2),
            hiddenDot.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            hiddenDot.widthAnchor.constraint(equalToConstant: 6),
            hiddenDot.heightAnchor.constraint(equalToConstant: 6),
        ])
        return cell
    }

    private func makeWindowCard(_ win: WindowDescriptor, index: Int) -> WindowCardView {
        let card = WindowCardView()
        SnapGroupController.shared.attach(to: card, id: win.id)
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        card.layer?.borderWidth = 2
        card.layer?.borderColor = NSColor.clear.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false

        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = 7
        image.layer?.masksToBounds = true
        image.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(image)
        card.imageView = image

        if let cgID = win.cgID, cgID != 0 {
            let target = CGSize(width: 176, height: 110)
            let warm = ThumbnailCache.shared.cachedThumbnail(for: cgID, targetSize: target)
            if let warm { image.image = warm }
            // Show the warm bitmap instantly, but still kick off an async refresh
            // whenever the entry is missing or stale.
            if warm == nil || !ThumbnailCache.shared.isWarmEntryFresh(for: cgID, targetSize: target) {
                Task { @MainActor in
                    let img = await ThumbnailCache.shared.thumbnail(for: win, targetSize: target)
                    self.applyThumbnail(img, to: win.id)
                }
            }
        } else {
            image.image = ThumbnailCache.shared.appIcon(for: win.owner.pid)
        }

        let badge = NSTextField(labelWithString: "\(index + 1)")
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.textColor = .white
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        badge.layer?.cornerRadius = 8
        badge.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(badge)

        let caption = win.title?.isEmpty == false ? win.title! : win.owner.bundleID
        let title = NSTextField(labelWithString: SnapGroupController.shared.badge(win.id) +
            (flat ? (appNames[win.owner.pid] ?? "") + " · " + caption : caption))
        title.font = .systemFont(ofSize: 10, weight: .medium)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.alignment = .center
        title.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(title)

        let minBadge = NSTextField(labelWithString: L10n.text("window.minimized"))
        minBadge.font = .systemFont(ofSize: 9, weight: .semibold)
        minBadge.textColor = .white
        minBadge.wantsLayer = true
        minBadge.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.85).cgColor
        minBadge.layer?.cornerRadius = 6
        minBadge.isHidden = !win.state.isMinimized
        minBadge.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(minBadge)
        card.minimizedBadge = minBadge

        let pid = win.owner.pid
        let wid = win.id
        card.onClick = { [weak self] in
            guard let self,
                  self.flat || self.selectedPID == pid,
                  let idx = self.windows.firstIndex(where: { $0.id == wid }),
                  idx < self.navigableWindowCount else { return }
            self.selectedWindowIndex = idx
            if self.flat { self.commit(); return }
            self.focusRow = .windows
            self.syncWindowSelection()
            self.commitWindowAt(idx)
        }

        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalToConstant: 168),
            image.topAnchor.constraint(equalTo: card.topAnchor),
            image.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            image.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            image.heightAnchor.constraint(equalToConstant: 105),
            badge.topAnchor.constraint(equalTo: image.topAnchor, constant: 5),
            badge.leadingAnchor.constraint(equalTo: image.leadingAnchor, constant: 5),
            badge.widthAnchor.constraint(equalToConstant: 20),
            badge.heightAnchor.constraint(equalToConstant: 16),
            minBadge.topAnchor.constraint(equalTo: image.topAnchor, constant: 5),
            minBadge.trailingAnchor.constraint(equalTo: image.trailingAnchor, constant: -5),
            title.topAnchor.constraint(equalTo: image.bottomAnchor, constant: 3),
            title.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 2),
            title.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -2),
            title.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4),
        ])
        return card
    }

    private func updateSelection() {
        guard let app = currentApp() else { return }
        for (pid, view) in appCells {
            let selected = focusRow == .apps && pid == app.processIdentifier
            view.pillView?.isHidden = !selected
            view.layer?.borderWidth = 0
        }
        for (id, card) in windowCards {
            let selected = focusRow == .windows && id == selectedWindowID
            card.layer?.borderColor = selected ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
        }
    }

    private func layoutPanel() {
        guard let panel, let content = panel.contentView else { return }
        rootStack?.layoutSubtreeIfNeeded()
        let fit = rootStack?.fittingSize ?? content.fittingSize

        // Center on the display containing the pointer (Quartz -> AppKit conversion).
        let snap = DisplayCache.shared.snapshot
        let mouseQ = ScreenGeometry.appKitToQuartz(NSEvent.mouseLocation, appKitFlipY: snap.appKitFlipY)
        let display = snap.display(containing: mouseQ) ?? snap.primary
        let size = CGSize(width: ScreenGeometry.switcherWidth(fitting: fit.width, display: display), height: fit.height)
        var centerAppKit = CGPoint(x: NSScreen.main?.frame.midX ?? size.width / 2,
                                   y: (NSScreen.main?.frame.midY ?? 0))
        if let display {
            centerAppKit = ScreenGeometry.quartzToAppKit(
                CGPoint(x: display.workArea.midX, y: display.bounds.midY - display.bounds.height * 0.22),
                appKitFlipY: snap.appKitFlipY
            )
        }
        let origin = CGPoint(x: centerAppKit.x - size.width / 2,
                             y: centerAppKit.y - size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

// MARK: - Private view helpers

private class ClickableView: NSView {
    var onClick: (() -> Void)?
    var pillView: NSView?
    var hiddenDot: NSView?

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class WindowCardView: ClickableView {
    var imageView: NSImageView?
    var minimizedBadge: NSTextField?

    func setThumbnail(_ image: NSImage) {
        imageView?.image = image
    }
}

/// Borderless, non-activating glass panel for the Cmd-Tab Plus switcher.
private final class CommandTabPanel: NSPanel {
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
        visual.translatesAutoresizingMaskIntoConstraints = false
        contentView = visual
    }
}

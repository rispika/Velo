import AppKit
import ApplicationServices
import Combine
import SwiftUI
import UniformTypeIdentifiers
import VeloCore

// MARK: - Shared view model

/// Single source of truth driving every Settings tab.
/// Mirrors `SettingsStore` config, `DisplayCache` Dock-Lock prerequisites and
/// `HotKeyCenter` registration failures, so toggles flipped from the MenuBar
/// refresh the window immediately with zero stale state.
@MainActor
final class SettingsViewModel: ObservableObject {
    @Published fileprivate var selection: SettingsSection? = .general
    @Published private(set) var config = SettingsStore.shared.config
    @Published private(set) var failedShortcuts: Set<ShortcutActionID> = []
    @Published private(set) var prereqs = DisplayCache.shared.readDockLockPrerequisites()

    private var observerTokens: [NSObjectProtocol] = []

    init() {
        refreshFailedShortcuts()
        let nc = NotificationCenter.default
        observerTokens.append(nc.addObserver(
            forName: SettingsStore.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.settingsDidChange() }
        })
        observerTokens.append(nc.addObserver(
            forName: DisplayCache.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.displayCacheDidChange() }
        })
    }

    func update(_ mutate: (inout VeloConfiguration) -> Void) {
        SettingsStore.shared.update(mutate)
    }

    func refreshFailedShortcuts() {
        failedShortcuts = HotKeyCenter.shared.failedActions
    }

    func refreshPrereqs() {
        prereqs = DisplayCache.shared.readDockLockPrerequisites()
    }

    private func settingsDidChange() {
        config = SettingsStore.shared.config
        refreshPrereqs()
        // `AppCoordinator` reloads Carbon hotkeys inside a main-actor task scheduled
        // by its earlier-registered observer; yield once so `failedActions` is read
        // after that reload has completed.
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.refreshFailedShortcuts()
        }
    }

    private func displayCacheDidChange() {
        refreshPrereqs()
        config = SettingsStore.shared.config
    }
}

/// Native macOS settings window (`NavigationSplitView` sidebar + grouped `Form` detail),
/// 760×540, System Settings–grade layout with zero custom chrome.
@MainActor
public final class SettingsWindowController: NSObject {
    public static let shared = SettingsWindowController()

    /// Wired by `AppCoordinator` to Worker C's Dock Lock controller.
    /// Called with the selected display UUID when enabling; returns `false` to veto.
    public var onRequestDockLockEnable: ((String?) -> Bool)?

    private var window: NSWindow?

    private override init() { super.init() }

    private lazy var viewModel = SettingsViewModel()

    func showWorkspaces() {
        viewModel.selection = .workspaces
        show()
    }

    public func show() {
        if window == nil {
            let root = SettingsRootView(viewModel: viewModel, onLanguageChange: { [weak self] in
                self?.window?.title = L10n.text("settings.title")
            })
            let vc = NSHostingController(rootView: root)
            let win = NSWindow(contentViewController: vc)
            win.title = L10n.text("settings.title")
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.contentMinSize = NSSize(width: 720, height: 480)
            win.setContentSize(NSSize(width: 760, height: 540))
            win.isReleasedWhenClosed = false
            win.center()
            window = win
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

// MARK: - Root

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general, shortcuts, snapping, workspaces, trackFlow, dock, switcher, exclusions, diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general:      return L10n.text("settings.general")
        case .shortcuts:    return L10n.text("settings.shortcuts")
        case .snapping:     return L10n.text("settings.snapping")
        case .workspaces:   return L10n.text("settings.workspaces")
        case .trackFlow:    return "TrackFlow"
        case .dock:         return L10n.text("dock.title")
        case .switcher:     return L10n.text("settings.switcher")
        case .exclusions:   return L10n.text("settings.exclusions")
        case .diagnostics:  return L10n.text("settings.diagnostics")
        }
    }

    var icon: String {
        switch self {
        case .general:      return "gearshape"
        case .shortcuts:    return "keyboard"
        case .snapping:     return "rectangle.split.2x1"
        case .workspaces:   return "rectangle.3.group"
        case .trackFlow:    return "hand.draw"
        case .dock:         return "dock.rectangle"
        case .switcher:     return "square.grid.2x2"
        case .exclusions:   return "nosign"
        case .diagnostics:  return "waveform.path.ecg"
        }
    }
}

private var versionLabel: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "–"
    let build = info?["CFBundleVersion"] as? String ?? "–"
    return "Velo \(version) (\(build))"
}

private struct SettingsRootView: View {
    @ObservedObject var viewModel: SettingsViewModel
    let onLanguageChange: () -> Void

    @AppStorage(L10n.preferenceKey) private var language = VeloLanguage.system

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $viewModel.selection) { section in
                Label(section.title, systemImage: section.icon)
                    .tag(section)
            }
            .id(language)
            .safeAreaInset(edge: .bottom) {
                Text(versionLabel).font(.caption).foregroundStyle(.secondary).padding(10)
            }
            .navigationSplitViewColumnWidth(min: 176, ideal: 218)
        } detail: {
            detailView(for: viewModel.selection ?? .general)
                .id(language)
        }
        .onChange(of: language) { _, _ in onLanguageChange() }
        .frame(minWidth: 720, minHeight: 480)
    }

    @ViewBuilder
    private func detailView(for section: SettingsSection) -> some View {
        switch section {
        case .general:     GeneralSettingsView(viewModel: viewModel)
        case .shortcuts:   ShortcutsSettingsView(viewModel: viewModel)
        case .snapping:    SnappingSettingsView(viewModel: viewModel)
        case .workspaces:  WorkspaceSettingsView(viewModel: viewModel)
        case .trackFlow:   TrackFlowSettingsView(viewModel: viewModel)
        case .dock:        DockSettingsView(viewModel: viewModel)
        case .switcher:    SwitcherSettingsView(viewModel: viewModel)
        case .exclusions:  ExclusionsSettingsView(viewModel: viewModel)
        case .diagnostics: DiagnosticsSettingsView(viewModel: viewModel)
        }
    }
}

// MARK: - Binding helpers

/// `WritableKeyPath` is a non-Sendable class; boxing it lets SwiftUI's `@Sendable`
/// `Binding` closures capture it without warnings. The root value type is `Sendable`,
/// so sharing the key path is safe.
private struct SettingKeyPath<T>: @unchecked Sendable {
    let value: WritableKeyPath<VeloConfiguration, T>
}

private func storeBinding<T>(_ keyPath: WritableKeyPath<VeloConfiguration, T>) -> Binding<T> {
    let kp = SettingKeyPath(value: keyPath)
    return Binding(
        get: { SettingsStore.shared.config[keyPath: kp.value] },
        set: { newValue in SettingsStore.shared.update { $0[keyPath: kp.value] = newValue } }
    )
}

private func boolToggle(_ title: String, _ keyPath: WritableKeyPath<VeloConfiguration, Bool>, hint: String? = nil) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Toggle(title, isOn: storeBinding(keyPath))
        if let hint {
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 1. General

private struct GeneralSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    private static let accentPresets: [(key: String, hex: String)] = [
        ("color.blue", "#0A84FF"), ("color.purple", "#BF5AF2"), ("color.pink", "#FF375F"),
        ("color.orange", "#FF9F0A"), ("color.green", "#30D158"), ("color.gray", "#98989D"),
    ]

    var body: some View {
        Form {
            Section {
                LanguagePicker()
            }

            Section(L10n.text("settings.startup")) {
                Text(versionLabel).font(.headline).textSelection(.enabled)
                boolToggle(L10n.text("settings.launchAtLogin"), \.launchAtLogin)
                Toggle(L10n.text("settings.showMenuBarIcon"), isOn: Binding(
                    get: { viewModel.config.showMenuBarIcon },
                    set: { v in
                        viewModel.update { $0.showMenuBarIcon = v }
                        MenuBarController.shared.setVisible(v)
                    }
                ))
            }

            Section(L10n.text("settings.snappingSection")) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L10n.text("settings.snapMargin"))
                        Spacer()
                        Text("\(Int(SettingsStore.shared.config.snapMargin)) pt")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: storeBinding(\.snapMargin), in: 0...32, step: 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L10n.text("settings.edgeThreshold"))
                        Spacer()
                        Text("\(Int(SettingsStore.shared.config.edgeTriggerThreshold)) pt")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: storeBinding(\.edgeTriggerThreshold), in: 8...64, step: 1)
                }
            }

            Section(L10n.text("settings.appearance")) {
                HStack(spacing: 12) {
                    Text(L10n.text("settings.accentColor"))
                    Spacer()
                    ForEach(Self.accentPresets, id: \.hex) { key, hex in
                        Button {
                            viewModel.update { $0.accentHex = hex }
                        } label: {
                            Circle()
                                .fill(Self.color(hex: hex))
                                .frame(width: 20, height: 20)
                                .overlay {
                                    if viewModel.config.accentHex.uppercased() == hex.uppercased() {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text(key))
                        .accessibilityLabel(L10n.text(key))
                    }
                }
                boolToggle(L10n.text("settings.respectStageManager"), \.respectStageManager)
                boolToggle(L10n.text("settings.animateSnaps"), \.animateSnaps)
                boolToggle(L10n.text("settings.haptics"), \.hapticsEnabled)
                boolToggle(L10n.text("settings.cycleLayouts"), \.subsequentCycleEnabled,
                           hint: L10n.text("settings.cycleLayouts.hint"))
            }

            Section(L10n.text("settings.data")) {
                HStack {
                    Button(L10n.text("settings.export")) { exportConfig() }
                    Button(L10n.text("settings.import")) { importConfig() }
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
    }

    private func exportConfig() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "velo-config.json"
        panel.prompt = L10n.text("action.save")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsStore.shared.exportJSON().write(to: url, options: .atomic)
        } catch {
            showConfigurationError(title: "settings.exportFailed", detail: "settings.exportFailed.hint")
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("action.open")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsStore.shared.importJSON(Data(contentsOf: url))
        } catch {
            showConfigurationError(title: "settings.importFailed", detail: "settings.importFailed.hint")
        }
    }

    private func showConfigurationError(title: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text(title)
        alert.informativeText = L10n.text(detail)
        alert.addButton(withTitle: L10n.text("action.ok"))
        alert.runModal()
    }

    private static func color(hex: String) -> Color {
        var s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        var rgb: UInt64 = 0
        Scanner(string: s).scanHexInt64(&rgb)
        return Color(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}

// MARK: - 2. Layouts & Shortcuts

private struct ShortcutsSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    @State private var query = ""
    @State private var activeAction: ShortcutActionID?
    @State private var confirmingReset = false

    private static let groups: [(titleKey: String, ids: [ShortcutActionID])] = [
        ("shortcuts.layouts", [
            .leftHalf, .rightHalf, .topHalf, .bottomHalf,
            .maximize, .almostMaximize, .maximizeHeight, .center, .restore,
        ]),
        ("shortcuts.zones", [
            .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds,
            .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
            .nextDisplay, .previousDisplay, .groupNextDisplay, .groupPreviousDisplay, .makeLarger, .makeSmaller,
        ]),
    ] + ShortcutActionID.extendedGroups + [
        ("shortcuts.tiling", [.autoTileTwo, .autoTileThree, .autoTileQuad, .autoTileMaster, .tileWide, .tileLeft70, .tileRight70]),
        ("power.stash", [.stashLeft, .stashRight, .stashBottom, .peek]),
        ("shortcuts.quickActions", [.toggleSafeMode, .hideAllWindows, .hideOtherWindows, .closeWindow, .quitApp]),
    ]

    private var displayMatches: [ShortcutActionID] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ShortcutActionID.displayShortcutActions }
        if L10n.text("shortcuts.displayPerspective").localizedCaseInsensitiveContains(trimmed) {
            return ShortcutActionID.displayShortcutActions
        }
        return ShortcutActionID.displayShortcutActions.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField(L10n.text("shortcuts.search"), text: $query)
                    .textFieldStyle(.roundedBorder)
                Button(L10n.text("shortcuts.reset")) {
                    activeAction = nil
                    confirmingReset = true
                }
                .alert(L10n.text("shortcuts.confirmReset"), isPresented: $confirmingReset) {
                    Button(L10n.text("shortcuts.reset"), role: .destructive) {
                        viewModel.update {
                            $0.shortcuts = VeloConfiguration.defaultShortcuts()
                            $0.disabledShortcuts = []
                        }
                    }
                    Button(L10n.text("ring.cancel"), role: .cancel) {}
                }
                .controlSize(.small)
            }
            .padding(10)

            List {
                if !displayMatches.isEmpty {
                    Section(L10n.text("shortcuts.displayPerspective")) {
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle(L10n.text("shortcuts.displayPerspective.enabled"),
                                   isOn: storeBinding(\.displayShortcutsEnabled))
                            Text(L10n.text("shortcuts.displayPerspective.enabled.hint"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle(L10n.text("shortcuts.displayPerspective.warpCursor"),
                                   isOn: storeBinding(\.warpCursorOnDisplayFocus))
                            Text(L10n.text("shortcuts.displayPerspective.warpCursor.hint"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(displayMatches) { action in
                            HStack(spacing: 8) {
                                Toggle("", isOn: Binding(
                                    get: { viewModel.config.isShortcutIndividuallyEnabled(action) },
                                    set: { enabled in
                                        viewModel.update { $0.setShortcutEnabled(enabled, for: action) }
                                    }
                                ))
                                .labelsHidden()
                                .controlSize(.small)
                                .accessibilityLabel(L10n.format("shortcuts.actionEnabled", action.displayName))

                                Text(action.displayName)
                                if viewModel.failedShortcuts.contains(action) {
                                    failedShortcutBadge
                                }
                                Spacer()
                                ShortcutRecorderView(
                                    action: action,
                                    binding: viewModel.config.shortcuts[action.rawValue],
                                    activeAction: $activeAction,
                                    onChange: { newValue in
                                        viewModel.update { $0.assignShortcut(newValue, to: action) }
                                    }
                                )
                            }
                            .disabled(!viewModel.config.displayShortcutsEnabled)
                            .opacity(viewModel.config.displayShortcutsEnabled ? 1 : 0.55)
                        }
                    }
                }
                ForEach(Self.groups, id: \.titleKey) { group in
                    let matches = group.ids.filter {
                        query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query)
                    }
                    if !matches.isEmpty {
                        Section(L10n.text(group.titleKey)) {
                            ForEach(matches) { action in
                                HStack {
                                    Text(action.displayName)
                                    if viewModel.failedShortcuts.contains(action) {
                                        failedShortcutBadge
                                    }
                                    Spacer()
                                    ShortcutRecorderView(
                                        action: action,
                                        binding: viewModel.config.shortcuts[action.rawValue],
                                        activeAction: $activeAction,
                                        onChange: { newValue in
                                            viewModel.update { $0.assignShortcut(newValue, to: action) }
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: query) { activeAction = nil }
        .onAppear { viewModel.refreshFailedShortcuts() }
    }

    private var failedShortcutBadge: some View {
        Text(L10n.text("shortcuts.registrationFailed"))
            .font(.caption2)
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.12), in: Capsule())
            .help(L10n.text("shortcuts.registrationFailed.hint"))
    }
}

// MARK: - 3. Snapping & Island

private struct SnappingSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            SafeModeSettings(viewModel: viewModel)
            NativeTilingWarning()
            Section(L10n.text("snapping.title")) {
                boolToggle(L10n.text("snapping.edge"), \.edgeSnapEnabled,
                           hint: L10n.text("snapping.edge.hint"))
                boolToggle(L10n.text("snapping.unsnap"), \.unsnapOnDragEnabled,
                           hint: L10n.text("snapping.unsnap.hint"))
                boolToggle(L10n.text("snapping.island"), \.snapIslandEnabled,
                           hint: L10n.text("snapping.island.hint"))
                Picker(L10n.text("power.island"), selection: storeBinding(\.power.island)) {
                    ForEach(IslandPreset.allCases, id: \.self) { preset in
                        Text(L10n.text("island." + preset.rawValue)).tag(preset)
                    }
                }
                boolToggle(L10n.text("group.enabled"), \.power.snapGroups, hint: L10n.text("group.enabled.hint"))
                boolToggle("Aero Shake", \.aeroShakeEnabled,
                           hint: L10n.text("snapping.aeroShake.hint"))
            }
            Section {
                boolToggle(L10n.text("power.drag"), \.power.dragEnabled)
                if viewModel.config.power.dragEnabled {
                    Picker(L10n.text("power.move"), selection: storeBinding(\.power.move)) {
                        ForEach(DragChord.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker(L10n.text("power.resize"), selection: storeBinding(\.power.resize)) {
                        ForEach(DragChord.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if viewModel.config.power.move == viewModel.config.power.resize {
                        Text(L10n.text("power.duplicate")).foregroundStyle(.orange)
                    }
                    boolToggle(L10n.text("power.background"), \.power.background)
                }
                boolToggle(L10n.text("power.stash"), \.power.stash, hint: L10n.text("power.peek"))
            }
            Section(L10n.text("ring.title")) {
                Picker(L10n.text("ring.key"), selection: storeBinding(\.power.ring)) {
                    ForEach(RingKey.allCases, id: \.self) { key in
                        Text(key == .off ? L10n.text("ring.off") : String(describing: key).uppercased()).tag(key)
                    }
                }
                Text(L10n.text("ring.hint")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct DeleteProfileButton: View {
    let name: String
    let onDelete: () -> Void
    @State private var confirming = false

    var body: some View {
        Button(L10n.text("power.delete"), role: .destructive) { confirming = true }
            .alert(L10n.format("power.confirmDelete", name), isPresented: $confirming) {
                Button(L10n.text("power.delete"), role: .destructive, action: onDelete)
                Button(L10n.text("ring.cancel"), role: .cancel) {}
            }
    }
}

private struct WorkspaceSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject private var controller = PowerController.shared
    @State private var profileName = ""

    var body: some View {
        Form {
            WorkspaceSection()
            Section(L10n.text("power.profiles")) {
                boolToggle(L10n.text("power.auto"), \.power.autoRestore)
                HStack {
                    TextField(L10n.text("power.name"), text: $profileName)
                    Button(L10n.text("power.save")) {
                        let name = profileName
                        profileName = ""
                        Task { await controller.save(name: name) }
                    }
                }
                ForEach(controller.profiles) { profile in
                    HStack {
                        Text(profile.name).lineLimit(1)
                        Spacer()
                        Button(L10n.text("menu.restore")) { Task { await controller.restore(profile) } }
                            .disabled(profile.signature != DisplayCache.shared.snapshot.signature)
                        DeleteProfileButton(name: profile.name) { controller.delete(profile) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct WorkspaceSection: View {
    @ObservedObject private var controller = WorkspaceController.shared
    @ObservedObject private var power = PowerController.shared
    @State private var name = ""
    @State private var editingOriginalName: String?
    @State private var readable: Bool?
    private var nameConflict: Bool {
        editingOriginalName != nil && editingOriginalName != trimmed &&
            controller.profiles.contains { $0.name == trimmed }
    }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    @State private var focus = ""
    @State private var hidden = ""
    @State private var mode = ""
    @State private var island = IslandPreset.standard
    @State private var layouts: [DisplayProfile] = []

    var body: some View {
        Section(L10n.text("workspace.title")) {
            ForEach(controller.profiles) { profile in
                HStack {
                    Button(profile.name) { controller.activate(profile.name) }
                    if controller.active == profile.name { Image(systemName: "checkmark") }
                    Spacer()
                    Button {
                        guard let url = profile.link else { NSSound.beep(); return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    } label: {
                        Label(L10n.text("workspace.copy"), systemImage: "link").labelStyle(.iconOnly)
                    }.help(L10n.text("workspace.copy"))
                    Button(L10n.text("workspace.edit")) {
                        editingOriginalName = profile.name
                        name = profile.name
                        focus = profile.focusApp
                        hidden = profile.hideApps.joined(separator: ", ")
                        mode = profile.mode
                        island = profile.island
                        layouts = profile.layouts
                    }
                    DeleteProfileButton(name: profile.name) {
                        if editingOriginalName == profile.name { resetEditor() }
                        controller.set(profile, remove: true)
                    }
                }
            }
            TextField(L10n.text("workspace.name"), text: $name)
            if !trimmed.isEmpty && !WorkspaceProfile.valid(trimmed) {
                Text(L10n.text("workspace.invalid")).foregroundStyle(.red)
            }
            if nameConflict { Text(L10n.text("workspace.conflict")).foregroundStyle(.red) }
            Picker(L10n.text("power.island"), selection: $island) {
                ForEach(IslandPreset.allCases, id: \.self) { Text(L10n.text("island." + $0.rawValue)).tag($0) }
            }
            Menu(L10n.text("power.profiles")) {
                ForEach(power.profiles) { profile in
                    Button(profile.name) {
                        layouts.removeAll { $0.signature == profile.signature }
                        layouts.append(profile)
                    }
                }
            }.disabled(power.profiles.isEmpty)
            ForEach(layouts) { profile in
                HStack {
                    Text(profile.name)
                    Spacer()
                    Button(L10n.text("workspace.remove")) { layouts.removeAll { $0.id == profile.id } }
                }
            }
            TextField(L10n.text("workspace.focus"), text: $focus)
            AppChooser { focus = $0 }
            TextField(L10n.text("workspace.hide"), text: $hidden)
            AppChooser { id in
                var ids = hidden.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if !ids.contains(id) { ids.append(id) }
                hidden = ids.joined(separator: ", ")
            }
            TextField(L10n.text("workspace.mode"), text: $mode)
            if !mode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                controller.profiles.contains(where: { !$0.mode.isEmpty }) {
                VStack(alignment: .leading, spacing: 6) {
                    if let readable {
                        Label(L10n.text(readable ? "workspace.readable" : "workspace.unreadable"),
                              systemImage: readable ? "checkmark.circle" : "exclamationmark.triangle")
                        if !readable {
                            Button(L10n.text("workspace.access")) {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                    }
                }.task {
                    let file = WorkspaceController.focusFile
                    while !Task.isCancelled {
                        readable = await Task.detached(priority: .utility) { (try? Data(contentsOf: file)) != nil }.value
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    }
                }
            }
            Text(L10n.text("workspace.hint")).font(.caption).foregroundStyle(.secondary)
            Button(L10n.text("workspace.save")) {
                controller.set(WorkspaceProfile(name: name, layouts: layouts, island: island,
                                                focusApp: focus, hideApps: hidden, mode: mode), replacing: editingOriginalName)
                resetEditor()
            }.disabled(!WorkspaceProfile.valid(trimmed) || nameConflict)
            if editingOriginalName != nil {
                Button(L10n.text("workspace.cancel")) { resetEditor() }
            }
        }
    }

    private func resetEditor() {
        editingOriginalName = nil
        island = .standard
        name = ""
        focus = ""
        hidden = ""
        mode = ""
        layouts = []
    }
}

// MARK: - 4. TrackFlow

private struct TrackFlowSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section(L10n.text("trackFlow.title")) {
                boolToggle(L10n.text("trackFlow.enable"), \.trackFlowEnabled,
                           hint: L10n.text("trackFlow.enable.hint"))
                Toggle(L10n.text("trackFlow.option"), isOn: Binding(
                    get: { viewModel.config.trackFlowRequiresOption == true },
                    set: { enabled in viewModel.update { $0.trackFlowRequiresOption = enabled } }
                ))
                Text(L10n.text("trackFlow.optionHint")).font(.caption).foregroundStyle(.secondary)
                boolToggle(L10n.text("trackFlow.divider"), \.splitDividerEnabled,
                           hint: L10n.text("trackFlow.divider.hint"))
            }

            Section(L10n.text("trackFlow.gestures")) {
                gestureRow(L10n.text("trackFlow.swipe"), L10n.text("trackFlow.swipe.hint"))
                gestureRow(L10n.text("trackFlow.keepSwiping"), L10n.text("trackFlow.keepSwiping.hint"))
                gestureRow(L10n.text("trackFlow.swipeDown"), L10n.text("trackFlow.swipeDown.hint"))
                gestureRow(L10n.text("trackFlow.pinch"), L10n.text("trackFlow.pinch.hint"))
                gestureRow(L10n.text("trackFlow.spread"), L10n.text("trackFlow.fullScreen"))
                gestureRow(L10n.text("trackFlow.escape"), L10n.text("trackFlow.undoMaximize"))
            }
        }
        .formStyle(.grouped)
    }

    private func gestureRow(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
    }
}

// MARK: - 5. Dock

private struct DockSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    private var prereqs: DockLockPrerequisites {
        viewModel.prereqs
    }

    private var displays: [DisplayInfo] {
        DisplayCache.shared.snapshot.displays
    }

    private var displaySelection: Binding<String?> {
        Binding(
            get: { viewModel.config.dockLockDisplayUUID },
            set: { newValue in viewModel.update { $0.dockLockDisplayUUID = newValue } }
        )
    }

    var body: some View {
        Form {
            Section(L10n.text("dock.title")) {
                boolToggle(L10n.text("dock.hoverPreview"), \.dockPreviewEnabled,
                           hint: L10n.text("dock.hoverPreview.hint"))
                boolToggle(L10n.text("dock.clickToggle"), \.flickDockEnabled,
                           hint: L10n.text("dock.clickToggle.hint"))
            }

            Section(L10n.text("dock.lock")) {
                Toggle(L10n.text("dock.lock.enable"), isOn: Binding(
                    get: { viewModel.config.dockLockEnabled },
                    set: { newValue in
                        if newValue, let request = SettingsWindowController.shared.onRequestDockLockEnable {
                            guard request(viewModel.config.dockLockDisplayUUID) else {
                                viewModel.refreshPrereqs()
                                return
                            }
                        }
                        viewModel.update { $0.dockLockEnabled = newValue }
                    }
                ))

                Picker(L10n.text("dock.lock.display"), selection: displaySelection) {
                    Text(L10n.text("dock.lock.auto")).tag(String?.none)
                    ForEach(displays) { display in
                        Text(displayTitle(display)).tag(Optional(display.uuid))
                    }
                }

                HStack(spacing: 8) {
                    prereqBadge(L10n.text("dock.lock.bottom"), ok: prereqs.dockAtBottom)
                    prereqBadge(L10n.text("dock.lock.autoHideOff"), ok: prereqs.autoHideDisabled)
                    prereqBadge(L10n.text("dock.lock.separateSpacesOn"), ok: prereqs.separateSpacesEnabled)
                    Spacer()
                    Button(L10n.text("dock.lock.recheck")) { viewModel.refreshPrereqs() }
                        .controlSize(.small)
                }

                if !prereqs.isSatisfied {
                    ForEach(prereqs.missingDescriptions, id: \.self) { desc in
                        Label(desc, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { viewModel.refreshPrereqs() }
    }

    private func displayTitle(_ display: DisplayInfo) -> String {
        if let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
        }) {
            let primary = display.isPrimary ? L10n.text("display.primary") : ""
            return "\(screen.localizedName)\(primary) · \(Int(display.bounds.width)) × \(Int(display.bounds.height))"
        }
        let index = (displays.firstIndex { $0.id == display.id } ?? 0) + 1
        let primary = display.isPrimary ? L10n.text("display.primary") : ""
        return L10n.format(
            "display.label", index, primary, String(Int(display.bounds.width)), String(Int(display.bounds.height))
        )
    }

    private func prereqBadge(_ title: String, ok: Bool) -> some View {
        Label(title, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
            .font(.caption)
            .foregroundStyle(ok ? .green : .orange)
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((ok ? Color.green : Color.orange).opacity(0.12), in: Capsule())
    }
}

// MARK: - 6. Switcher & Mission Control

private struct SwitcherSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section("Cmd-Tab Plus") {
                boolToggle(L10n.text("switcher.enable"), \.commandTabPlusEnabled,
                           hint: L10n.text("switcher.enable.hint"))
                Picker(L10n.text("power.trigger"), selection: storeBinding(\.power.optionTab)) {
                    Text("⌘Tab").tag(false)
                    Text("⌥Tab").tag(true)
                }
                boolToggle(L10n.text("power.flat"), \.power.flat)
                boolToggle(L10n.text("power.vm"), \.power.bypassVM)
            }
            Section(L10n.text("switcher.keyboardShortcuts")) {
                legendRow(viewModel.config.power.optionTab ? "⌥Tab" : "⌘Tab", L10n.text("switcher.open"))
                legendRow(viewModel.config.power.optionTab ? "⌥`" : "⌘`", L10n.text("switcher.cycleWindows"))
                legendRow("1 – 9", L10n.text("switcher.jump"))
                legendRow("⌃W", L10n.text("switcher.closeWindow"))
                legendRow("⌃Q", L10n.text("switcher.quitApp"))
                legendRow("⌃H", L10n.text("switcher.hideApp"))
            }

            Section("Mission Control Pro") {
                boolToggle(L10n.text("missionControl.enable"), \.missionControlProEnabled,
                           hint: L10n.text("missionControl.enable.hint"))
            }
            Section(L10n.text("missionControl.shortcuts")) {
                legendRow("×", L10n.text("action.closeWindow"))
                legendRow("⌘W", L10n.text("action.closeWindow"))
                legendRow("⌘Q", L10n.text("action.quitApp"))
                legendRow(L10n.text("missionControl.middleClick"), L10n.text("action.closeWindow"))
            }
        }
        .formStyle(.grouped)
    }

    private func legendRow(_ keys: String, _ action: String) -> some View {
        HStack {
            Text(keys).font(.body.monospaced()).frame(minWidth: 72, alignment: .leading)
            Text(action).foregroundStyle(.secondary)
            Spacer()
        }
    }
}

// MARK: - 7. Exclusions

private struct ExclusionsSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    @State private var scope: ExclusionScope = .all

    private var excluded: [String] {
        viewModel.config[exclusions: scope]
    }

    var body: some View {
        Form {
            Section {
                boolToggle(L10n.text("exclusions.fullScreen"), \.excludeFullscreen,
                           hint: L10n.text("exclusions.fullScreen.hint"))
            }

            Section {
                Picker(L10n.text("exclusions.scope"), selection: $scope) {
                    ForEach(ExclusionScope.allCases, id: \.self) { module in
                        Text(L10n.text("exclusions." + module.rawValue)).tag(module)
                    }
                }
                Text(L10n.text("exclusions.scopeHint")).font(.caption).foregroundStyle(.secondary)
            }
            Section(L10n.format("exclusions.count", excluded.count)) {
                if excluded.isEmpty {
                    Text(L10n.text("exclusions.empty")).foregroundStyle(.secondary)
                }
                ForEach(excluded, id: \.self) { bundleID in
                    HStack {
                        Text(appName(for: bundleID))
                        Text(bundleID).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.text("exclusions.remove")) { remove(bundleID) }
                            .controlSize(.small)
                    }
                }
            }

            Section {
                HStack {
                    AppChooser(add: add)
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
    }

    private func appName(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }

    private func add(_ bundleID: String) {
        viewModel.update { cfg in
            if !cfg[exclusions: scope].contains(bundleID) {
                cfg[exclusions: scope].append(bundleID)
            }
        }
    }

    private func remove(_ bundleID: String) {
        viewModel.update { $0[exclusions: scope].removeAll { $0 == bundleID } }
    }
}

private struct AppChooser: View {
    let add: (String) -> Void

    var body: some View {
        HStack {
            Menu(L10n.text("exclusions.addRunning")) {
                let apps = WindowIndex.shared.regularRunningApps()
                if apps.isEmpty {
                    Text(L10n.text("exclusions.noRunning")).disabled(true)
                }
                ForEach(apps, id: \.processIdentifier) { app in
                    if let bundleID = app.bundleIdentifier {
                        Button(app.localizedName ?? bundleID) {
                            add(bundleID)
                        }
                    }
                }
            }
            Button(L10n.text("exclusions.chooseApp")) { chooseApp() }
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.prompt = L10n.text("action.choose")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let bundleID = Bundle(url: url)?.bundleIdentifier
            ?? url.deletingPathExtension().lastPathComponent
        add(bundleID)
    }
}

// MARK: - 8. Diagnostics

private struct DiagnosticsSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    @State private var telemetry = Telemetry.shared.snapshot()
    @State private var hubRunning = EventHub.shared.isRunning
    @State private var axTrusted = AXIsProcessTrusted()
    @State private var screenRecording = ThumbnailCache.shared.hasScreenRecordingPermission

    var body: some View {
        Form {
            Section(L10n.text("diagnostics.eventPipeline")) {
                Text(versionLabel).font(.headline).textSelection(.enabled)
                metricRow(L10n.text("diagnostics.hubStatus"), value: hubRunning ? L10n.text("diagnostics.running") : L10n.text("diagnostics.stopped"),
                          tint: hubRunning ? .green : .orange)
                metricRow(L10n.text("diagnostics.tapEvents"), value: "\(telemetry.totalTapEvents)")
                metricRow(L10n.text("diagnostics.averageLatency"), value: String(format: "%.1f µs", telemetry.avgCallbackMicros))
                metricRow(L10n.text("diagnostics.p99Latency"), value: "≤ \(telemetry.p99BucketMicros) µs")
                metricRow(L10n.text("diagnostics.maxLatency"), value: "\(telemetry.maxCallbackMicros) µs")
                metricRow(L10n.text("diagnostics.tapDisables"), value: "\(telemetry.tapDisableCount)",
                          tint: telemetry.tapDisableCount > 0 ? .orange : nil)
                metricRow(L10n.text("diagnostics.droppedIntents"), value: "\(telemetry.droppedIntents)",
                          tint: telemetry.droppedIntents > 0 ? .orange : nil)
            }

            Section(L10n.text("diagnostics.thumbnailCache")) {
                metricRow(L10n.text("diagnostics.prewarm"), value:
                    "\(ThumbnailCache.shared.prewarmHits) / \(ThumbnailCache.shared.prewarmCaptures)")
                metricRow(L10n.text("diagnostics.hitRate"), value: String(format: "%.0f%%", telemetry.thumbnailHitRate * 100))
                metricRow(L10n.text("diagnostics.cacheSize"), value: String(format: "%.1f MB",
                                                     Double(telemetry.thumbnailBytesInCache) / 1_048_576))
            }

            Section(L10n.text("diagnostics.memory")) {
                metricRow(L10n.text("diagnostics.rss"), value: String(format: "%.0f MB", telemetry.residentMemoryMB))
            }

            Section(L10n.text("permissions.title")) {
                HStack {
                    Label(L10n.text("permissions.accessibility"), systemImage: "accessibility")
                    Spacer()
                    permissionBadge(axTrusted)
                    Button(L10n.text("permissions.openSettings")) { openPrivacyPane("Privacy_Accessibility") }
                        .controlSize(.small)
                }
                HStack {
                    Label(L10n.text("permissions.screenRecording"), systemImage: "rectangle.dashed.badge.record")
                    Spacer()
                    permissionBadge(screenRecording)
                    Button(L10n.text("permissions.request")) { ThumbnailCache.shared.requestScreenRecordingPermission() }
                        .controlSize(.small)
                    Button(L10n.text("permissions.openSettings")) { openPrivacyPane("Privacy_ScreenCapture") }
                        .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()) { _ in
            refresh()
        }
    }

    private func refresh() {
        telemetry = Telemetry.shared.snapshot()
        hubRunning = EventHub.shared.isRunning
        axTrusted = AXIsProcessTrusted()
        screenRecording = ThumbnailCache.shared.hasScreenRecordingPermission
    }

    private func metricRow(_ title: String, value: String, tint: Color? = nil) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(tint ?? .secondary)
                .monospacedDigit()
        }
    }

    private func permissionBadge(_ granted: Bool) -> some View {
        Text(granted ? L10n.text("permissions.granted") : L10n.text("permissions.denied"))
            .font(.caption)
            .foregroundStyle(granted ? .green : .orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background((granted ? Color.green : Color.orange).opacity(0.12), in: Capsule())
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct SafeModeSettings: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject private var safe = SafeModeController.shared
    @State private var bundle = ""
    @State private var keyword = ""

    var body: some View {
        Section(L10n.text("safe.title")) {
            Toggle(L10n.text("safe.title"), isOn: Binding(
                get: { safe.enabled }, set: { safe.set($0 ? .on : .off) }))
            Toggle(L10n.text("safe.auto"), isOn: storeBinding(\.safeModeAutoDetect))
            Toggle(L10n.text("safe.skip"), isOn: storeBinding(\.safeModeSkipPrivacyInSwitcher))
            Text(L10n.text("safe.hint")).font(.caption).foregroundStyle(.secondary)
            editor("safe.apps", \.safeModePrivacyBundleIDs, $bundle)
            editor("safe.keywords", \.safeModePrivacyTitleKeywords, $keyword)
        }
    }

    @ViewBuilder
    private func editor(_ key: String, _ path: WritableKeyPath<VeloConfiguration, [String]>,
                        _ input: Binding<String>) -> some View {
        let value = input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        HStack {
            TextField(L10n.text(key), text: input)
            Button {
                viewModel.update { $0[keyPath: path].append(value) }
                input.wrappedValue = ""
            } label: { Image(systemName: "plus") }
            .disabled(value.isEmpty || viewModel.config[keyPath: path].contains(value))
        }
        ForEach(viewModel.config[keyPath: path], id: \.self) { entry in
            HStack {
                Text(entry)
                Spacer()
                Button {
                    viewModel.update { $0[keyPath: path].removeAll { $0 == entry } }
                } label: { Image(systemName: "minus") }
            }
        }
    }
}

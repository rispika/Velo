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

    public func show() {
        if window == nil {
            let vc = NSHostingController(rootView: SettingsRootView())
            let win = NSWindow(contentViewController: vc)
            win.title = "设置"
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
    case general, shortcuts, snapping, trackFlow, dock, switcher, exclusions, diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general:      return "通用"
        case .shortcuts:    return "布局与快捷键"
        case .snapping:     return "分屏与悬浮岛"
        case .trackFlow:    return "TrackFlow"
        case .dock:         return "Dock 增强"
        case .switcher:     return "Cmd-Tab 与调度中心"
        case .exclusions:   return "排除应用"
        case .diagnostics:  return "性能与诊断"
        }
    }

    var icon: String {
        switch self {
        case .general:      return "gearshape"
        case .shortcuts:    return "keyboard"
        case .snapping:     return "rectangle.split.2x1"
        case .trackFlow:    return "hand.draw"
        case .dock:         return "dock.rectangle"
        case .switcher:     return "square.grid.2x2"
        case .exclusions:   return "nosign"
        case .diagnostics:  return "waveform.path.ecg"
        }
    }
}

private struct SettingsRootView: View {
    @StateObject private var viewModel = SettingsViewModel()
    @State private var selection: SettingsSection? = .general

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selection) { section in
                Label(section.title, systemImage: section.icon)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 176, ideal: 196)
        } detail: {
            detailView(for: selection ?? .general)
        }
        .frame(minWidth: 720, minHeight: 480)
    }

    @ViewBuilder
    private func detailView(for section: SettingsSection) -> some View {
        switch section {
        case .general:     GeneralSettingsView(viewModel: viewModel)
        case .shortcuts:   ShortcutsSettingsView(viewModel: viewModel)
        case .snapping:    SnappingSettingsView(viewModel: viewModel)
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

    private static let accentPresets: [(String, String)] = [
        ("蓝", "#0A84FF"), ("紫", "#BF5AF2"), ("粉", "#FF375F"),
        ("橙", "#FF9F0A"), ("绿", "#30D158"), ("灰", "#98989D"),
    ]

    var body: some View {
        Form {
            Section("启动与显示") {
                boolToggle("登录时自动启动", \.launchAtLogin)
                Toggle("在菜单栏显示图标", isOn: Binding(
                    get: { viewModel.config.showMenuBarIcon },
                    set: { v in
                        viewModel.update { $0.showMenuBarIcon = v }
                        MenuBarController.shared.setVisible(v)
                    }
                ))
            }

            Section("分屏") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("分屏边距")
                        Spacer()
                        Text("\(Int(SettingsStore.shared.config.snapMargin)) pt")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: storeBinding(\.snapMargin), in: 0...32, step: 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("边缘触发距离")
                        Spacer()
                        Text("\(Int(SettingsStore.shared.config.edgeTriggerThreshold)) pt")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: storeBinding(\.edgeTriggerThreshold), in: 8...64, step: 1)
                }
            }

            Section("外观与交互") {
                HStack(spacing: 12) {
                    Text("强调色")
                    Spacer()
                    ForEach(Self.accentPresets, id: \.1) { name, hex in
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
                        .help(name)
                    }
                }
                boolToggle("尊重台前调度（Stage Manager）", \.respectStageManager)
                boolToggle("分屏动画", \.animateSnaps)
                boolToggle("触感反馈", \.hapticsEnabled)
                boolToggle("连续按键循环布局", \.subsequentCycleEnabled,
                           hint: "重复触发同一快捷键时在宽度档位间平滑循环")
            }

            Section("数据") {
                HStack {
                    Button("导出配置…") { exportConfig() }
                    Button("导入配置…") { importConfig() }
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
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsStore.shared.exportJSON().write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        do {
            try SettingsStore.shared.importJSON(data)
        } catch {
            NSAlert(error: error).runModal()
        }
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

    private static let groups: [(title: String, ids: [ShortcutActionID])] = [
        ("布局", [
            .leftHalf, .rightHalf, .topHalf, .bottomHalf, .centerHalf,
            .maximize, .almostMaximize, .maximizeHeight, .center, .restore,
        ]),
        ("分区、显示器与缩放", [
            .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds,
            .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
            .nextDisplay, .previousDisplay, .makeLarger, .makeSmaller,
        ]),
        ("智能平铺", [.autoTileTwo, .autoTileThree, .autoTileQuad]),
        ("快捷操作", [.hideAllWindows, .hideOtherWindows, .closeWindow, .quitApp]),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("搜索快捷键…", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button("恢复默认快捷键") {
                    viewModel.update { $0.shortcuts = VeloConfiguration.defaultShortcuts() }
                }
                .controlSize(.small)
            }
            .padding(10)

            List {
                ForEach(Self.groups, id: \.title) { group in
                    let matches = group.ids.filter {
                        query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query)
                    }
                    if !matches.isEmpty {
                        Section(group.title) {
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
                                        onChange: { newValue in
                                            viewModel.update { cfg in
                                                if let newValue {
                                                    cfg.shortcuts[action.rawValue] = newValue
                                                } else {
                                                    cfg.shortcuts.removeValue(forKey: action.rawValue)
                                                }
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { viewModel.refreshFailedShortcuts() }
    }

    private var failedShortcutBadge: some View {
        Text("注册失败/被系统占用")
            .font(.caption2)
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.12), in: Capsule())
            .help("该快捷键未能注册，可能被系统或其他应用占用")
    }
}

// MARK: - 3. Snapping & Island

private struct SnappingSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section("窗口吸附") {
                boolToggle("边缘分屏", \.edgeSnapEnabled,
                           hint: "拖动窗口到屏幕边缘时显示吸附预览并自动平铺")
                boolToggle("拖动取消吸附", \.unsnapOnDragEnabled,
                           hint: "从已吸附尺寸拖动时恢复原始窗口尺寸")
                boolToggle("悬浮分屏岛", \.snapIslandEnabled,
                           hint: "拖动至屏幕顶部呼出图标胶囊，含左右半屏、四宫格、上下半屏三组共 8 个布局区域")
                boolToggle("Aero Shake", \.aeroShakeEnabled,
                           hint: "快速左右抖动窗口标题栏以隐藏/恢复其他应用")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 4. TrackFlow

private struct TrackFlowSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section("TrackFlow 标题栏手势") {
                boolToggle("启用 TrackFlow", \.trackFlowEnabled,
                           hint: "在窗口标题栏上使用方向性滑动手势")
                boolToggle("实时分屏分割条", \.splitDividerEnabled,
                           hint: "TrackFlow 展开多窗布局时显示可拖拽分割条")
            }

            Section("手势速查") {
                gestureRow("标题栏双指滑动", "在标题栏上双指水平滑动切换候选窗口")
                gestureRow("继续滑动", "展开多级候选列表")
                gestureRow("向下划", "最小化当前窗口")
                gestureRow("双指捏合", "关闭窗口；张开捏合退出应用")
                gestureRow("双指张开", "切换全屏")
                gestureRow("1 秒内按 Esc", "撤销最大化")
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
            Section("Dock 增强") {
                boolToggle("窗口悬停预览", \.dockPreviewEnabled,
                           hint: "鼠标悬停 Dock 图标时显示窗口实时缩略图")
                boolToggle("点击 Dock 图标切换显示/最小化", \.flickDockEnabled,
                           hint: "点击前台应用的 Dock 图标将其最小化，再次点击恢复显示")
            }

            Section("Dock 锁定") {
                Toggle("启用 Dock 锁定", isOn: Binding(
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

                Picker("锁定到显示器", selection: displaySelection) {
                    Text("自动（主显示器）").tag(String?.none)
                    ForEach(displays) { display in
                        Text(displayTitle(display)).tag(Optional(display.uuid))
                    }
                }

                HStack(spacing: 8) {
                    prereqBadge("Dock 位于底部", ok: prereqs.dockAtBottom)
                    prereqBadge("已关闭自动隐藏", ok: prereqs.autoHideDisabled)
                    prereqBadge("独立空间已开启", ok: prereqs.separateSpacesEnabled)
                    Spacer()
                    Button("重新检测") { viewModel.refreshPrereqs() }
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
        let index = (displays.firstIndex { $0.id == display.id } ?? 0) + 1
        let primary = display.isPrimary ? "（主）" : ""
        return "显示器 \(index)\(primary) · \(Int(display.bounds.width))×\(Int(display.bounds.height))"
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
                boolToggle("启用 Cmd-Tab Plus", \.commandTabPlusEnabled,
                           hint: "增强型应用切换器，带实时窗口缩略图")
            }
            Section("快捷键图例") {
                legendRow("⌘Tab", "打开切换器")
                legendRow("⌘`", "在同应用窗口间循环")
                legendRow("1 – 9", "直接跳转第 N 个候选")
                legendRow("W", "关闭候选窗口")
                legendRow("Q", "退出候选应用")
                legendRow("H", "隐藏候选应用")
            }

            Section("Mission Control Pro") {
                boolToggle("启用 Mission Control Pro", \.missionControlProEnabled,
                           hint: "增强型调度中心，支持窗口缩略图与快捷操作")
            }
            Section("Mission Control 快捷键") {
                legendRow("×", "关闭窗口")
                legendRow("⌘W", "关闭窗口")
                legendRow("⌘Q", "退出应用")
                legendRow("中键点击", "关闭窗口")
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

    private var excluded: [String] {
        viewModel.config.excludedBundleIDs
    }

    var body: some View {
        Form {
            Section {
                boolToggle("排除全屏窗口", \.excludeFullscreen,
                           hint: "全屏状态下的窗口不参与分屏与快捷键操作")
            }

            Section("已排除的应用（\(excluded.count)）") {
                if excluded.isEmpty {
                    Text("暂无排除项").foregroundStyle(.secondary)
                }
                ForEach(excluded, id: \.self) { bundleID in
                    HStack {
                        Text(appName(for: bundleID))
                        Text(bundleID).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("移除") { remove(bundleID) }
                            .controlSize(.small)
                    }
                }
            }

            Section {
                HStack {
                    Menu("＋ 添加运行中应用") {
                        let apps = WindowIndex.shared.regularRunningApps()
                        if apps.isEmpty {
                            Text("无可用应用").disabled(true)
                        }
                        ForEach(apps, id: \.processIdentifier) { app in
                            if let bundleID = app.bundleIdentifier {
                                Button(app.localizedName ?? bundleID) {
                                    add(bundleID)
                                }
                            }
                        }
                    }
                    Button("＋ 选择 App…") { chooseApp() }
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
            if !cfg.excludedBundleIDs.contains(bundleID) {
                cfg.excludedBundleIDs.append(bundleID)
            }
        }
    }

    private func remove(_ bundleID: String) {
        viewModel.update { $0.excludedBundleIDs.removeAll { $0 == bundleID } }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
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
            Section("事件管道") {
                metricRow("EventHub 状态", value: hubRunning ? "运行中" : "已停止",
                          tint: hubRunning ? .green : .orange)
                metricRow("Tap 事件总数", value: "\(telemetry.totalTapEvents)")
                metricRow("平均回调耗时", value: String(format: "%.1f µs", telemetry.avgCallbackMicros))
                metricRow("P99 回调耗时", value: "≤ \(telemetry.p99BucketMicros) µs")
                metricRow("最大回调耗时", value: "\(telemetry.maxCallbackMicros) µs")
                metricRow("Tap 禁用次数", value: "\(telemetry.tapDisableCount)",
                          tint: telemetry.tapDisableCount > 0 ? .orange : nil)
                metricRow("丢弃意图数", value: "\(telemetry.droppedIntents)",
                          tint: telemetry.droppedIntents > 0 ? .orange : nil)
            }

            Section("缩略图缓存") {
                metricRow("命中率", value: String(format: "%.0f%%", telemetry.thumbnailHitRate * 100))
                metricRow("缓存占用", value: String(format: "%.1f MB",
                                                     Double(telemetry.thumbnailBytesInCache) / 1_048_576))
            }

            Section("内存") {
                metricRow("进程 RSS", value: String(format: "%.0f MB", telemetry.residentMemoryMB))
            }

            Section("系统权限") {
                HStack {
                    Label("辅助功能", systemImage: "accessibility")
                    Spacer()
                    permissionBadge(axTrusted)
                    Button("打开系统设置") { openPrivacyPane("Privacy_Accessibility") }
                        .controlSize(.small)
                }
                HStack {
                    Label("屏幕录制", systemImage: "rectangle.dashed.badge.record")
                    Spacer()
                    permissionBadge(screenRecording)
                    Button("请求授权") { ThumbnailCache.shared.requestScreenRecordingPermission() }
                        .controlSize(.small)
                    Button("打开系统设置") { openPrivacyPane("Privacy_ScreenCapture") }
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
        Text(granted ? "已授权" : "未授权")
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

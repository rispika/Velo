import AppKit
import ApplicationServices
import Combine
import SwiftUI
import VeloCore

/// Clean 2-step native welcome & permission window.
/// Step 1 live-polls Accessibility & Screen Recording permission badges;
/// Step 2 shows the feature overview and completes onboarding.
@MainActor
public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    public static let shared = OnboardingWindowController()

    /// Posted when the retained onboarding window is about to close, so the
    /// SwiftUI side can stop its permission polling timer.
    public static let willCloseNotification = Notification.Name("Velo.OnboardingWindow.willClose")
    /// Posted every time `show()` brings the window forward, so polling can
    /// resume if the window was closed mid-onboarding and reopened.
    public static let didShowNotification = Notification.Name("Velo.OnboardingWindow.didShow")

    private var window: NSWindow?

    private override init() { super.init() }

    public func showIfNeeded() {
        if !SettingsStore.shared.config.hasCompletedOnboarding {
            show()
        }
    }

    public func show() {
        if window == nil {
            let vc = NSHostingController(rootView: OnboardingRootView())
            let win = NSWindow(contentViewController: vc)
            win.title = "Velo"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 460, height: 460))
            win.center()
            win.delegate = self
            window = win
        }
        window?.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: Self.didShowNotification, object: self)
        NSApp.activate()
    }

    public func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.post(name: Self.willCloseNotification, object: self)
    }
}

/// Owns the 1 Hz permission poll. `start()`/`stop()` are idempotent; the timer
/// exists only while Step 1 is visible in an open window.
@MainActor
private final class PermissionPoller: ObservableObject {
    @Published private(set) var axTrusted = AXIsProcessTrusted()
    @Published private(set) var screenRecording = ThumbnailCache.shared.hasScreenRecordingPermission

    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        axTrusted = AXIsProcessTrusted()
        screenRecording = ThumbnailCache.shared.hasScreenRecordingPermission
    }
}

private struct OnboardingRootView: View {
    @State private var step = 0
    @StateObject private var poller = PermissionPoller()

    var body: some View {
        VStack(spacing: 0) {
            if step == 0 {
                permissionStep
            } else {
                featureStep
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if step == 0 { poller.start() }
        }
        .onDisappear {
            poller.stop()
        }
        .onChange(of: step) { _, newStep in
            if newStep == 0 {
                poller.start()
            } else {
                poller.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: OnboardingWindowController.willCloseNotification)) { _ in
            poller.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: OnboardingWindowController.didShowNotification)) { _ in
            if step == 0 { poller.start() }
        }
    }

    // MARK: Step 1 — Permissions

    private var permissionStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("欢迎使用 Velo")
                    .font(.title2.weight(.semibold))
                Text("原生 macOS 窗口管理：边缘分屏、悬浮分屏岛、TrackFlow、Dock 增强与 Cmd-Tab Plus。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                permissionRow(
                    title: "辅助功能",
                    detail: "用于全局快捷键、窗口移动与分屏布局",
                    granted: poller.axTrusted,
                    requestTitle: "打开系统设置",
                    request: { openPrivacyPane("Privacy_Accessibility") }
                )
                permissionRow(
                    title: "屏幕录制",
                    detail: "用于 Dock 窗口预览与 Cmd-Tab Plus 实时缩略图",
                    granted: poller.screenRecording,
                    requestTitle: "请求授权",
                    request: {
                        ThumbnailCache.shared.requestScreenRecordingPermission()
                        openPrivacyPane("Privacy_ScreenCapture")
                    }
                )
            }
            .padding(.vertical, 4)

            Spacer()

            HStack {
                Spacer()
                Button("继续") { step = 1 }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        requestTitle: String,
        request: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(granted ? "已授权" : "未授权")
                .font(.caption)
                .foregroundStyle(granted ? .green : .orange)
            Button {
                request()
            } label: {
                Text(requestTitle)
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Step 2 — Features

    private var featureStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("核心功能")
                .font(.title2.weight(.semibold))

            VStack(spacing: 10) {
                featureRow("rectangle.split.2x1", "边缘分屏与悬浮分屏岛",
                           "拖动到屏幕边缘或顶部即可平铺、填补空位")
                featureRow("hand.draw", "TrackFlow 标题栏手势",
                           "双指滑动切换窗口，捏合关闭，张开全屏")
                featureRow("dock.rectangle", "Dock 增强",
                           "悬停实时缩略图预览与防误触 Dock 锁定")
                featureRow("square.grid.2x2", "Cmd-Tab Plus 与 Mission Control Pro",
                           "缩略图切换器与增强型调度中心")
                featureRow("keyboard", "46+ 布局与可自定义快捷键",
                           "在设置中一键录制全局热键")
            }

            Spacer()

            HStack {
                Spacer()
                Button("开始使用") {
                    SettingsStore.shared.update { $0.hasCompletedOnboarding = true }
                    NSApp.keyWindow?.close()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
            }
        }
    }

    private func featureRow(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 28)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

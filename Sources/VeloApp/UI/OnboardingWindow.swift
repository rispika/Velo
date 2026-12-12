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
            win.setContentSize(NSSize(width: 540, height: 580))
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
    @AppStorage(L10n.preferenceKey) private var language = VeloLanguage.system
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
        .id(language)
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
                Text(L10n.text("onboarding.welcome"))
                    .font(.title2.weight(.semibold))
                Text(L10n.text("onboarding.intro"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            LanguagePicker()
                .fixedSize()

            VStack(spacing: 10) {
                permissionRow(
                    title: L10n.text("permissions.accessibility"),
                    detail: L10n.text("onboarding.accessibilityDetail"),
                    granted: poller.axTrusted,
                    requestTitle: L10n.text("permissions.openSettings"),
                    request: {
                        // kAXTrustedCheckOptionPrompt is imported as mutable global state in Swift 6.
                        let key = "AXTrustedCheckOptionPrompt"
                        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                        openPrivacyPane("Privacy_Accessibility")
                    }
                )
                permissionRow(
                    title: L10n.text("permissions.screenRecording"),
                    detail: L10n.text("onboarding.screenRecordingDetail"),
                    granted: poller.screenRecording,
                    requestTitle: L10n.text("permissions.request"),
                    request: {
                        ThumbnailCache.shared.requestScreenRecordingPermission()
                        openPrivacyPane("Privacy_ScreenCapture")
                    }
                )
            }
            .padding(.vertical, 4)

            NativeTilingWarning()
            Spacer()

            HStack {
                Spacer()
                Button(L10n.text("onboarding.continue")) { step = 1 }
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
            Text(granted ? L10n.text("permissions.granted") : L10n.text("permissions.denied"))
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
            Text(L10n.text("onboarding.features"))
                .font(.title2.weight(.semibold))

            VStack(spacing: 10) {
                featureRow("rectangle.split.2x1", L10n.text("onboarding.snappingTitle"),
                           L10n.text("onboarding.snappingDetail"))
                featureRow("hand.draw", L10n.text("trackFlow.title"),
                           L10n.text("onboarding.trackFlowDetail"))
                featureRow("dock.rectangle", L10n.text("dock.title"),
                           L10n.text("onboarding.dockDetail"))
                featureRow("square.grid.2x2", L10n.text("onboarding.switcherTitle"),
                           L10n.text("onboarding.switcherDetail"))
                featureRow("keyboard", L10n.text("onboarding.shortcutsTitle"),
                           L10n.text("onboarding.shortcutsDetail"))
            }

            Spacer()

            HStack {
                Spacer()
                Button(L10n.text("onboarding.start")) {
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

struct NativeTilingWarning: View {
    @State private var conflict = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if conflict {
                Label(L10n.text("tiling.conflict"), systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("tiling.open")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        guard #available(macOS 15, *) else { return }
        let domain = UserDefaults.standard.persistentDomain(forName: "com.apple.WindowManager")
        conflict = NativeTiling.hasConflict(
            edge: domain?["EnableTilingByEdgeDrag"] as? Bool,
            top: domain?["EnableTopTilingByEdgeDrag"] as? Bool
        )
    }
}

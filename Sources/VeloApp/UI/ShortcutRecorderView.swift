import AppKit
import SwiftUI
import VeloCore

/// Interactive macOS-native global hotkey recorder.
/// Click the pill to enter recording state; captures Carbon `keyCode` + `InputModifiers`
/// (requires at least one modifier). `Esc` cancels, `Delete`/`Backspace` clears the binding.
public struct ShortcutRecorderView: View {
    public let action: ShortcutActionID
    public let binding: ShortcutBinding?
    public let onChange: (ShortcutBinding?) -> Void

    @State private var isRecording = false
    @State private var modifierHint: String?

    public init(
        action: ShortcutActionID,
        binding: ShortcutBinding?,
        onChange: @escaping (ShortcutBinding?) -> Void
    ) {
        self.action = action
        self.binding = binding
        self.onChange = onChange
    }

    private var conflict: ShortcutActionID? {
        guard let binding else { return nil }
        return SettingsStore.shared.conflictingAction(for: binding, excluding: action)
    }

    private var label: String {
        if isRecording { return L10n.text("shortcuts.recording") }
        return binding?.displayLabel ?? L10n.text("shortcuts.record")
    }

    public var body: some View {
        HStack(spacing: 6) {
            Button {
                isRecording.toggle()
                modifierHint = nil
            } label: {
                Text(label)
                    .font(.callout.monospaced())
                    .frame(minWidth: 76, alignment: .center)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(isRecording ? .orange : nil)

            if isRecording, let modifierHint {
                Text(modifierHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let conflict {
                Text(L10n.format("shortcuts.conflict", conflict.displayName))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .background {
            if isRecording {
                HotkeyCaptureView(
                    isRecording: $isRecording,
                    onCapture: { captured in
                        isRecording = false
                        onChange(captured)
                    },
                    onCancel: {
                        isRecording = false
                    },
                    onClear: {
                        isRecording = false
                        onChange(nil)
                    },
                    onMissingModifier: {
                        modifierHint = L10n.text("shortcuts.modifierRequired")
                    }
                )
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
            }
        }
    }
}

private struct HotkeyCaptureView: NSViewRepresentable {
    @Binding var isRecording: Bool
    let onCapture: (ShortcutBinding) -> Void
    let onCancel: () -> Void
    let onClear: () -> Void
    let onMissingModifier: () -> Void

    func makeNSView(context: Context) -> HotkeyCaptureNSView {
        let v = HotkeyCaptureNSView()
        v.isRecording = isRecording
        v.onCapture = onCapture
        v.onCancel = onCancel
        v.onClear = onClear
        v.onMissingModifier = onMissingModifier
        return v
    }

    func updateNSView(_ nsView: HotkeyCaptureNSView, context: Context) {
        nsView.onCapture = onCapture
        nsView.onCancel = onCancel
        nsView.onClear = onClear
        nsView.onMissingModifier = onMissingModifier
        nsView.isRecording = isRecording
        if isRecording {
            AppCoordinator.shared.setRecordingShortcut(true)
            if let window = nsView.window {
                nsView.activate(in: window)
            }
        } else {
            nsView.tearDown()
        }
    }

    static func dismantleNSView(_ nsView: HotkeyCaptureNSView, coordinator: Void) {
        nsView.tearDown()
    }
}

private final class HotkeyCaptureNSView: NSView {
    var isRecording = false
    var onCapture: ((ShortcutBinding) -> Void)?
    var onCancel: (() -> Void)?
    var onClear: (() -> Void)?
    var onMissingModifier: (() -> Void)?

    private var isCapturing = false
    private weak var observedWindow: NSWindow?
    private weak var priorFirstResponder: NSResponder?
    private var didResignObserver: NSObjectProtocol?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window, isRecording {
            activate(in: window)
        } else {
            tearDown()
        }
    }

    /// Grab first responder and watch for the host window losing key status.
    /// Idempotent: re-activating on the same window only re-asserts first responder.
    func activate(in window: NSWindow) {
        if isCapturing, observedWindow === window {
            if window.firstResponder !== self {
                window.makeFirstResponder(self)
            }
            return
        }
        tearDown()
        observedWindow = window
        if window.firstResponder !== self {
            priorFirstResponder = window.firstResponder
            window.makeFirstResponder(self)
        }
        didResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleWindowDidResignKey()
            }
        }
        isCapturing = true
        AppCoordinator.shared.setRecordingShortcut(true)
    }

    /// Restore first responder, drop the resign-key observer and let `EventRouter`
    /// pass global chords through again. Safe to call any number of times.
    func tearDown() {
        if let token = didResignObserver {
            NotificationCenter.default.removeObserver(token)
            didResignObserver = nil
        }
        if isCapturing, let window = observedWindow {
            if let prior = priorFirstResponder,
               ((prior as? NSView)?.window === window || prior === window) {
                window.makeFirstResponder(prior)
            } else if window.firstResponder === self {
                window.makeFirstResponder(nil)
            }
        }
        if isCapturing || isRecording {
            AppCoordinator.shared.setRecordingShortcut(false)
        }
        isCapturing = false
        observedWindow = nil
        priorFirstResponder = nil
    }

    private func handleWindowDidResignKey() {
        guard isRecording, isCapturing else { return }
        tearDown()
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording, isCapturing else {
            super.keyDown(with: event)
            return
        }
        let code = UInt32(event.keyCode)
        switch code {
        case HotkeyKeyCodes.escape:
            tearDown()
            onCancel?()
            return
        case HotkeyKeyCodes.delete, HotkeyKeyCodes.forwardDelete:
            tearDown()
            onClear?()
            return
        default:
            break
        }

        var mods = InputModifiers()
        let flags = event.modifierFlags
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.shift)   { mods.insert(.shift) }
        if flags.contains(.option)  { mods.insert(.option) }
        if flags.contains(.control) { mods.insert(.control) }

        guard !mods.isEmpty else {
            onMissingModifier?()
            return
        }
        tearDown()
        onCapture?(ShortcutBinding(keyCode: code, modifiers: mods))
    }
}

private enum HotkeyKeyCodes {
    static let escape: UInt32 = 53
    static let delete: UInt32 = 51
    static let forwardDelete: UInt32 = 117
}

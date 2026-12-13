import Carbon.HIToolbox
import Foundation
import VeloCore

/// Single-dispatcher Carbon global hotkey center.
/// Keyed by BOTH 4-char signature (`VELO`) AND numeric ID, with explicit dispatcher & registration status reporting.
@MainActor
public final class HotKeyCenter {
    public static let shared = HotKeyCenter()
    private static let signature: OSType = 0x56454C4F // 'VELO'

    public var onAction: ((ShortcutActionID) -> Void)?
    public private(set) var failedActions: Set<ShortcutActionID> = []
    public private(set) var dispatcherInstalled: Bool = false
    public private(set) var isSuspended: Bool = false

    private var eventHandler: EventHandlerRef?
    private var refsByID: [UInt32: EventHotKeyRef] = [:]
    private var actionByID: [UInt32: ShortcutActionID] = [:]
    private var nextID: UInt32 = 1

    private init() {
        installDispatcher()
    }

    /// Temporarily suspend all Carbon global hotkeys (e.g., while `ShortcutRecorderView` captures chords)
    /// so previously registered shortcuts reach the recorder's `keyDown` instead of firing actions.
    public func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        if suspended {
            unregisterAll()
        } else {
            _ = reload()
        }
    }

    /// Re-register all shortcuts from `SettingsStore.shared.config.shortcuts`.
    @discardableResult
    public func reload(from config: VeloConfiguration = SettingsStore.shared.config) -> [ShortcutActionID] {
        unregisterAll()
        if isSuspended { return [] }
        if !dispatcherInstalled {
            installDispatcher()
        }
        var failed: [ShortcutActionID] = []
        var seen = Set<ShortcutBinding>()
        for action in ShortcutActionID.allCases where config.shortcutEnabled(action) {
            guard let binding = config.shortcuts[action.rawValue] else { continue }
            if !seen.insert(binding).inserted || !dispatcherInstalled || !register(action: action, binding: binding) {
                failed.append(action)
            }
        }
        failedActions = Set(failed)
        return failed
    }

    public func unregisterAll() {
        for ref in refsByID.values {
            UnregisterEventHotKey(ref)
        }
        refsByID.removeAll(keepingCapacity: true)
        actionByID.removeAll(keepingCapacity: true)
        failedActions.removeAll(keepingCapacity: true)
        nextID = 1
    }

    @discardableResult
    public func register(action: ShortcutActionID, binding: ShortcutBinding) -> Bool {
        guard dispatcherInstalled else { return false }
        let id = nextID
        nextID &+= 1
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            binding.keyCode,
            Self.carbonModifiers(from: binding.modifiers),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        refsByID[id] = ref
        actionByID[id] = action
        return true
    }

    private func installDispatcher() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == HotKeyCenter.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
                MainActor.assumeIsolated {
                    if let action = center.actionByID[hotKeyID.id] {
                        center.onAction?(action)
                    }
                }
                return noErr
            },
            1,
            &spec,
            selfPtr,
            &eventHandler
        )
        dispatcherInstalled = (status == noErr && eventHandler != nil)
    }

    private static func carbonModifiers(from mods: InputModifiers) -> UInt32 {
        var flags: UInt32 = 0
        if mods.contains(.command) { flags |= UInt32(cmdKey) }
        if mods.contains(.option)  { flags |= UInt32(optionKey) }
        if mods.contains(.control) { flags |= UInt32(controlKey) }
        if mods.contains(.shift)   { flags |= UInt32(shiftKey) }
        return flags
    }
}
